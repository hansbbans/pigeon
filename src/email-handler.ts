import PostalMime from 'postal-mime';
import { storeExtractedLinksForItem } from './link-backfill';
import type { Env } from './types';
import { resolveFeedKey, resolveFeedDisplayName } from './normalize';
import { applyRoutingRules } from './routing-rules';
import { getFaviconForEmail } from './favicon';
import { extractOriginalUrlFromEmail } from './original-url';
import { ensureDatabaseSchema } from './migrations';
import { storedPaywallFlag } from './paywall';
import { assertBoundedIdentifier, boundedStoredUrl, MAX_TEXT_METADATA_BYTES, truncateUtf8 } from './content-size';

const MAX_CONTENT_SIZE = 900_000; // 900KB — stay under D1's 1MB row limit

function deriveSiteUrlFromOriginalUrl(originalUrl: string | null): string | null {
	if (!originalUrl) {
		return null;
	}

	try {
		const url = new URL(originalUrl);
		return `${url.origin}/`;
	} catch {
		return null;
	}
}

/**
 * Detect forwarded emails and extract the original sender.
 * Handles Gmail auto-forwards where DMARC rewrites the From header.
 */
function unwrapForward(
	parsed: { from?: { address?: string; name?: string }; subject?: string; headers?: { key: string; value: string }[]; text?: string },
	fromAddress: string,
	trustedForwarder: string | undefined,
): { fromAddress: string; fromName: string | undefined; subject: string } | null {
	if (!trustedForwarder) return null;
	if (fromAddress !== trustedForwarder.toLowerCase()) return null;

	const getHeader = (name: string): string | undefined =>
		parsed.headers?.find((h) => h.key.toLowerCase() === name)?.value;

	let originalAddress: string | undefined;
	let originalName: string | undefined;

	// 1. X-Google-Original-From: "Name <email>" or just "email"
	const xOriginalFrom = getHeader('x-google-original-from');
	if (xOriginalFrom) {
		const match = xOriginalFrom.match(/<([^>]+)>/);
		if (match) {
			originalAddress = match[1].toLowerCase();
			const namepart = xOriginalFrom.slice(0, xOriginalFrom.indexOf('<')).trim().replace(/^"|"$/g, '');
			if (namepart) originalName = namepart;
		} else {
			originalAddress = xOriginalFrom.trim().toLowerCase();
		}
	}

	// 2. X-Original-Sender header (some forwarding services)
	if (!originalAddress) {
		const xOriginalSender = getHeader('x-original-sender');
		if (xOriginalSender) {
			originalAddress = xOriginalSender.trim().toLowerCase();
		}
	}

	// 3. Parse forwarded message block from text body
	if (!originalAddress && parsed.text) {
		const fwdIdx = parsed.text.indexOf('---------- Forwarded message ---------');
		if (fwdIdx !== -1) {
			const block = parsed.text.slice(fwdIdx, fwdIdx + 500);
			const fromMatch = block.match(/From:\s*(?:(.*?)\s*<([^>]+)>|(.+))$/m);
			if (fromMatch) {
				originalAddress = (fromMatch[2] || fromMatch[3]).trim().toLowerCase();
				const bodyName = fromMatch[1]?.trim().replace(/^"|"$/g, '');
				if (bodyName && !originalName) originalName = bodyName;
			}
		}
	}

	if (!originalAddress) return null;

	// Strip "Fwd: " prefix from subject. The placeholder is applied afterwards, so a subject that is
	// only "Fwd:" does not become an empty title (clients reject an article without one).
	const subject = (parsed.subject ?? '').replace(/^Fwd:\s*/i, '').trim() || '(no subject)';

	console.log(`Forward unwrapped | forwarder=${trustedForwarder} original_sender=${truncateUtf8(originalAddress, MAX_TEXT_METADATA_BYTES)}`);

	return { fromAddress: originalAddress, fromName: originalName, subject };
}

export async function handleIncomingEmail(
	message: ForwardableEmailMessage,
	env: Env,
): Promise<void> {
	try {
		await ensureDatabaseSchema(env);

		// 1. Read raw email
		const rawEmail = await new Response(message.raw).arrayBuffer();
		const size = rawEmail.byteLength;

		// 2. Parse with postal-mime
		const parser = new PostalMime();
		const parsed = await parser.parse(rawEmail);

		// 3. Extract fields
		let fromAddress =
			parsed.from?.address?.toLowerCase() || message.from.toLowerCase();
		let fromName = parsed.from?.name || undefined;
		let subject = parsed.subject || '(no subject)';
		const replyToAddress = parsed.replyTo?.[0]?.address?.toLowerCase();

		// 3b. Unwrap forwarded emails (recover original sender)
		const forwarded = unwrapForward(parsed, fromAddress, env.TRUSTED_FORWARDER);
		if (forwarded) {
			fromAddress = forwarded.fromAddress;
			fromName = forwarded.fromName;
			subject = forwarded.subject;
		}

		// Parse date safely
		const parsedDate = parsed.date ? new Date(parsed.date) : null;
		const receivedAt =
			parsedDate && !isNaN(parsedDate.getTime())
				? parsedDate.toISOString()
				: new Date().toISOString();

		const messageId = parsed.messageId || crypto.randomUUID();
		// Identity fields must stay exact for routing and deduplication.
		assertBoundedIdentifier(fromAddress, 'Sender address');
		assertBoundedIdentifier(messageId, 'Message-ID');

		// 4. Resolve feed key and display name
		let feedKey = resolveFeedKey(parsed.headers, fromAddress, replyToAddress);
		assertBoundedIdentifier(feedKey, 'Feed key');
		let displayName = resolveFeedDisplayName(
			parsed.headers,
			fromName,
			fromAddress,
		);

		// 4b. Check routing rules for feed key override
		const routingOverride = await applyRoutingRules(env.DB, feedKey, {
			subject,
			fromName,
			fromAddress,
		});
		if (routingOverride) {
			console.log(`Routing rule matched | ${feedKey} → ${routingOverride.feedKey} subject="${truncateUtf8(subject, MAX_TEXT_METADATA_BYTES)}"`);
			feedKey = routingOverride.feedKey;
			assertBoundedIdentifier(feedKey, 'Feed key');
			if (routingOverride.displayName) {
				displayName = routingOverride.displayName;
			}
		}
		// Match rules against the original fields, then bound display-only metadata.
		const storedSubject = truncateUtf8(subject, MAX_TEXT_METADATA_BYTES);
		fromName = fromName ? truncateUtf8(fromName, MAX_TEXT_METADATA_BYTES) : undefined;
		displayName = truncateUtf8(displayName, MAX_TEXT_METADATA_BYTES);

		// 5. Content with size check
		const originalHtmlContent = parsed.html || '';
		let htmlContent = originalHtmlContent;
		const originalTextContent = parsed.text || '';
		let textContent = originalTextContent;
		const sourceContentSize = new Blob([htmlContent, textContent]).size;

		if (sourceContentSize > MAX_CONTENT_SIZE) {
			console.warn(
				`Content too large (${sourceContentSize} bytes), limiting stored body | feed_key=${feedKey} subject="${storedSubject}"`,
			);
			// Only drop the HTML when it cannot fit by itself; otherwise keep it and
			// let the text copy be truncated to the remaining budget below.
			if (textContent && new Blob([htmlContent]).size > MAX_CONTENT_SIZE) htmlContent = '';
		}

		// html_content is NOT NULL in schema — always store something
		// Plain text is stored in both fields for existing reader compatibility,
		// so give each copy half the total row-content budget.
		if (!htmlContent) textContent = truncateUtf8(textContent, MAX_CONTENT_SIZE / 2);
		const storedHtml = truncateUtf8(htmlContent || textContent || '(empty)', MAX_CONTENT_SIZE);
		textContent = truncateUtf8(textContent, MAX_CONTENT_SIZE - new Blob([storedHtml]).size);
		const contentSize = new Blob([storedHtml, textContent]).size;
		const originalUrl = boundedStoredUrl(extractOriginalUrlFromEmail({
			subject,
			htmlContent: originalHtmlContent || storedHtml,
			textContent: originalTextContent,
		}));
		const siteUrl = deriveSiteUrlFromOriginalUrl(originalUrl);

		// 6. D1 batch: upsert feed + insert item
		const id = crypto.randomUUID();
		const now = new Date().toISOString();
		const iconUrl = getFaviconForEmail(fromAddress);

		const results = await env.DB.batch<{ id: string }>([
				env.DB.prepare(
					`INSERT INTO feeds (feed_key, display_name, from_email, icon_url, site_url, first_seen_at, last_item_at, item_count)
					 VALUES (?, ?, ?, ?, ?, ?, ?, 0)
					 ON CONFLICT(feed_key) DO UPDATE SET
				   display_name = CASE
				     WHEN excluded.display_name NOT LIKE '%@%' AND feeds.display_name LIKE '%@%'
				       THEN excluded.display_name
				     -- Heal names stored with List-Id quotes before the phrase was unquoted.
				     WHEN feeds.display_name LIKE '"%"' AND excluded.display_name NOT LIKE '"%"'
				       THEN excluded.display_name
				     ELSE feeds.display_name
				   END,
				   icon_url = COALESCE(feeds.icon_url, excluded.icon_url),
				   site_url = COALESCE(feeds.site_url, excluded.site_url)
				 -- Only touch the row when something changes: the feed sync trigger fires on any
				 -- UPDATE that names these columns, and feed events are never compacted.
				 WHERE (excluded.display_name NOT LIKE '%@%' AND feeds.display_name LIKE '%@%')
				    OR (feeds.display_name LIKE '"%"' AND excluded.display_name NOT LIKE '"%"')
				    OR (feeds.icon_url IS NULL AND excluded.icon_url IS NOT NULL)
				    OR (feeds.site_url IS NULL AND excluded.site_url IS NOT NULL)`,
				).bind(feedKey, displayName, fromAddress, iconUrl, siteUrl, now, receivedAt),

			env.DB.prepare(
				`INSERT INTO items (
					id, feed_key, from_name, from_email, subject,
					html_content, text_content, original_url, message_id, received_at, content_size,
					is_paywalled
				 )
				 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
				 ON CONFLICT(message_id) DO UPDATE SET
				   original_url = excluded.original_url,
				   content_version = items.content_version + 1
				 WHERE items.original_url IS NULL AND excluded.original_url IS NOT NULL
				 RETURNING id`,
			).bind(
				id,
				feedKey,
				fromName || null,
				fromAddress,
				storedSubject,
				storedHtml,
				textContent || null,
				originalUrl,
				messageId,
				receivedAt,
				contentSize,
				// Read from the body as stored, so the flag describes what clients get.
				storedPaywallFlag(storedHtml),
			),
			env.DB.prepare(
				`UPDATE feeds
				 SET item_count = (SELECT COUNT(*) FROM items WHERE feed_key = ?),
				     last_item_at = (SELECT MAX(received_at) FROM items WHERE feed_key = ?)
				 WHERE feed_key = ?`,
			).bind(feedKey, feedKey, feedKey),
		]);

		// A conflict may fill in an older item's URL. Only an insert returns our new UUID.
		if (results?.[1]?.results?.[0]?.id === id) {
			await storeExtractedLinksForItem(env.DB, {
				id, feedKey, html: storedHtml, receivedAt, feedSiteUrl: siteUrl, itemOriginalUrl: originalUrl,
			}).catch(error => console.error('[Email] Link extraction failed', error instanceof Error ? error.message : String(error)));
		}

		console.log(
			`Email stored | feed_key=${feedKey} subject="${storedSubject}" size=${size} content_size=${contentSize} message_id=${messageId}`,
		);
	} catch (error) {
		console.error('Email processing failed', {
			from: message.from,
			to: message.to,
			error: error instanceof Error ? error.message : String(error),
		});
		// Don't rethrow — prevents Cloudflare retry loops
	}
}
