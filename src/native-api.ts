import { handleStoryMutation, storyTimelinePath } from './followed-stories';
import { requireApiAuth } from './api-auth';
import { handleEngagementIngestion } from './engagement';
import { handleReadingLogIngestion } from './reading-log';
import { ensureDatabaseSchema } from './migrations';
import { handleIncrementalSync } from './sync-api';
import { handleReaderState } from './reader-state';
import { handleLibraryArticles, handleLibraryListing } from './library-api';
import { handleMutationBatch } from './mutation-api';
import { handleImageProxy } from './image-proxy';
import { handlePersonalization } from './personalization-api';
import { handleStaleFeeds } from './stale-feeds-api';
import { handleBrowserArticleCount, handleBrowserArticles } from './browser-library-api';
import { handleSavedRequest } from './saved-items';
import { handleBrowserReaderSource, handleBrowserReadwiseSave, handleBrowserYouTubeProxy } from './browser-reading-api';
import { handleItemTranscriptRequest } from './item-transcripts';
import { errorMessage, methodError } from './shared';
import type { Env } from './types';
import { handleBrowserPush } from './web-push';

export async function handleNativeApiRequest(request: Request, env: Env): Promise<Response> {
	const authError = await requireApiAuth(request, env.API_PASSWORD);
	if (authError) {
		return authError;
	}
	const path = new URL(request.url).pathname;
	// Keep the public Worker on the cheap side of the 10 ms Free-plan CPU
	// limit. The ranking implementation runs in the dedicated helper Worker
	// and its SQLite-backed Durable Object; the original request and response
	// stay opaque at this boundary.
	if (path === '/api/v1/best-links') {
		if (request.method !== 'GET') return methodError('GET');
		return forwardRecommendations(request, env);
	}
	if (path === '/api/v1/recommendations') {
		if (request.method !== 'GET') {
			return new Response('Not found', { status: 404 });
		}
		return forwardRecommendations(request, env);
	}
	if (/^\/api\/v1\/items\/[^/]+\/whats-new$/.test(path)) {
		return request.method === 'GET' ? forwardRecommendations(request, env) : methodError('GET');
	}
	if (path === '/api/v1/whats-new/batch') {
		return request.method === 'POST' ? forwardRecommendations(request, env) : methodError('POST');
	}
	if (path === '/api/v1/edition' || path === '/api/v1/edition/complete') {
		const method = path === '/api/v1/edition' ? 'GET' : 'POST';
		if (request.method !== method) return methodError(method);
		return forwardRecommendations(request, env);
	}
	const storyList = path === '/api/v1/stories';
	const storyId = /^\/api\/v1\/stories\/([^/]+)$/.exec(path)?.[1];
	if (storyTimelinePath.test(path)) {
		return request.method === 'GET' ? forwardRecommendations(request, env) : methodError('GET');
	}
	if (storyList && request.method === 'GET') return forwardRecommendations(request, env);
	if (storyList && request.method !== 'POST') return methodError('GET, POST');
	if (storyId && !['PATCH', 'DELETE'].includes(request.method)) return methodError('PATCH, DELETE');
	if (path === '/api/v1/image-proxy') {
		if (request.method !== 'GET') return methodError('GET');
		return handleImageProxy(request);
	}
	if (path === '/api/v1/browser/reader-source') return handleBrowserReaderSource(request);
	if (path === '/api/v1/browser/youtube-proxy') return handleBrowserYouTubeProxy(request);
	if (path === '/api/v1/browser/readwise/save') return handleBrowserReadwiseSave(request);
	if (path === '/api/v1/browser/push/capabilities') return handleBrowserPush(request, env);

	try {
		await ensureDatabaseSchema(env);
	} catch (error) {
		console.error('[Migrations] Native reader request failed because database migration failed', error);
		return new Response('Database migration failed', { status: 503 });
	}

	if (storyList || storyId) {
		try {
			return await handleStoryMutation(request, env, storyId);
		} catch (error) {
			console.error('[Stories] Mutation failed', errorMessage(error));
			return new Response('Story service unavailable', { status: 503 });
		}
	}
	if (path === '/api/v1/engagement' && request.method === 'POST') {
		return handleEngagementIngestion(request, env);
	}
	if (path === '/api/v1/reading-log' && request.method === 'POST') {
		return handleReadingLogIngestion(request, env);
	}
	if (path === '/api/v1/sync' && request.method === 'GET') {
		return handleIncrementalSync(request, env);
	}
	if (path === '/api/v1/reader-state') return handleReaderState(request, env.DB);
	if (path === '/api/v1/library' && request.method === 'GET') {
		return handleLibraryListing(request, env);
	}
	if (path === '/api/v1/library/articles' && request.method === 'POST') {
		return handleLibraryArticles(request, env);
	}
	if (path === '/api/v1/mutations' && request.method === 'POST') {
		return handleMutationBatch(request, env);
	}
	if (path === '/api/v1/personalization') {
		return handlePersonalization(request, env);
	}
	if (path === '/api/v1/stale-feeds') {
		return handleStaleFeeds(request, env);
	}
	if (path === '/api/v1/browser/articles') {
		return handleBrowserArticles(request, env);
	}
	if (path === '/api/v1/browser/articles/count') {
		return handleBrowserArticleCount(request, env);
	}
	if (path === '/api/v1/browser/push/subscription') return handleBrowserPush(request, env);
	if (path === '/api/v1/saved' || path.startsWith('/api/v1/saved/')) return handleSavedRequest(request, env);
	const transcript = /^\/api\/v1\/items\/([^/]+)\/transcript$/.exec(path);
	if (transcript) return handleItemTranscriptRequest(request, env, transcript[1]);

	return new Response('Not found', { status: 404 });
}

async function forwardRecommendations(request: Request, env: Env): Promise<Response> {
	if (!env.RECOMMENDATIONS) {
		return new Response('Recommendation service unavailable', { status: 503 });
	}

	try {
		const stub = env.RECOMMENDATIONS.getByName('default');
		const forwardedRequest = new Request(request);
		// The public Worker has already authenticated this request. Do not pass
		// caller credentials into the internal helper boundary.
		forwardedRequest.headers.delete('authorization');
		forwardedRequest.headers.delete('cookie');
		return await stub.fetch(forwardedRequest);
	} catch (error) {
		console.error('[Recommendations] Durable Object request failed', errorMessage(error));
		return new Response('Recommendation service unavailable', { status: 503 });
	}
}
