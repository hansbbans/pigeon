import Foundation

/// Inputs shared by the sanitizer's benchmark and its equivalence test.
nonisolated enum StructuredHTMLSanitizerCorpus {
	static let baseURL = URL(string: "https://example.com/newsletter/issue-42")

	/// A newsletter body of about `targetBytes` UTF-8 bytes, built the way
	/// email newsletters are: layout tables with inline styles, tracked links
	/// with entities in their query strings, images with srcset and lazy
	/// sources, conditional comments, blocked style, script and svg blocks, and
	/// non-ASCII and emoji text right against the markup.
	static func newsletterBody(targetBytes: Int = 40_000) -> String {
		var html = """
		<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">\
		<title>Weekly — Issue 42</title><style type="text/css">body{margin:0;padding:0} .wrapper > td { color:#333; } \
		@media (max-width:600px){ td[class="stack"] { display:block !important; } a[href^="tel"]{color:inherit} }</style>\
		<script type="text/javascript">window.dataLayer = window.dataLayer || []; if (a < b && c > d) { track("open"); }</script>\
		</head><body style="margin:0;background:#f4f4f4">
		<!--[if mso]><table role="presentation" width="600"><tr><td><![endif]-->
		<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="wrapper" style="max-width:600px;margin:0 auto"><tbody><tr><td align="center" style="padding:24px 16px;">
		<span class=preheader style="display:none!important;opacity:0;color:transparent">This week: café notes, “smart quotes”, and 🚀 launches</span>

		"""
		var index = 0
		while html.utf8.count < targetBytes {
			html += section(index)
			index += 1
		}
		html += """
		<svg width="24" height="24" viewBox="0 0 24 24"><path d="M12 2L2 7l10 5 10-5-10-5z"/><title>logo</title></svg>
		<form action="https://example.com/subscribe" method="post"><input type="email" name="email"><button type="submit">Subscribe</button></form>
		<p style="font-size:12px;color:#999" class="footer">You’re receiving this because you subscribed. \
		<a href="https://example.com/unsubscribe?u=1&amp;id=2&amp;e=%7Bemail%7D" style="color:#999">Unsubscribe</a> · \
		<a href="mailto:hello@example.com">Contact</a> · © 2026 Example Media, Inc. — 123 Main St.</p>
		</td></tr></tbody></table>
		<!--[if mso]></td></tr></table><![endif]-->
		</body></html>
		"""
		return html
	}

	private static func section(_ index: Int) -> String {
		"""
		<h2 style="font-family:Georgia,serif;font-size:22px;line-height:1.3;margin:24px 0 8px" class="section-title" id="s\(index)">\
		Section \(index): Café déjà vu — “quotes” &amp; more 🚀</h2>
		<p style="margin:0 0 16px;line-height:1.6;font-size:16px" class="body-copy">Naïve résumé text with \
		<a href="https://click.example.com/track?u=abc123&amp;id=\(index)&amp;e=%7Bemail%7D&amp;url=https%3A%2F%2Fexample.com%2Fpost%2F\(index)" \
		target="_blank" rel="noopener noreferrer" style="color:#1a73e8;text-decoration:underline" \
		data-saferedirecturl="https://www.google.com/url?q=https://example.com/\(index)&amp;source=gmail">a tracked link</a>, \
		<strong>bold</strong>, <em>emphasis</em>,&nbsp;entities &#8217; &#x2014; &amp;amp; and 中文 テキスト 😀👍🏽é\u{301}.</p>
		<figure style="margin:0"><img src="https://cdn.example.com/img/\(index).jpg?w=600&amp;q=80" \
		srcset="https://cdn.example.com/img/\(index).jpg?w=600 1x, https://cdn.example.com/img/\(index).jpg?w=1200 2x" \
		width="600" height="400" alt="Image \(index) — “caption”" style="display:block;max-width:100%;height:auto" loading="lazy" decoding="async">\
		<figcaption style="font-size:13px;color:#666">Photo: Ünsplash · \(index)</figcaption></figure>
		<div class="lazy"><IMG data-src="/relative/\(index).png" data-srcset="/relative/\(index)@2x.png 2x, /relative/\(index)@3x.png 3x" \
		alt='single "quoted" alt' onerror="this.style.display='none'"></div>
		<ul style="padding-left:20px"><li>Item one — ✓</li><li>Item <code>two&lt;T&gt;</code></li><li>3 < 4 and 5 > 4</li></ul>
		<!-- tracking: section \(index) <b>not markup</b> -->
		<a href="javascript:alert(\(index))" onclick="steal()">bad link</a> <a href="  https://example.com/a?b=\(index)  ">spaced</a>
		<img src="https://open.example.com/pixel.gif?id=\(index)&amp;r=\(index * 7)" width="1" height="1" alt="" border="0" style="display:block">
		<table class="cta" role="presentation" cellpadding="0" cellspacing="0"><tr><td bgcolor="#000000" style="border-radius:4px;padding:12px 18px" class="stack">\
		<a href="https://example.com/cta?i=\(index)&amp;utm_source=newsletter&amp;utm_medium=email" style="color:#ffffff;font-weight:bold;text-decoration:none">Read more ›</a>\
		</td></tr></table>
		<blockquote cite="https://example.com/quote/\(index)">“A quote” — sömeone</blockquote><br><hr/>

		"""
	}

	/// Inputs that probe the scanner's edge cases. The equivalence test checks
	/// that the sanitizer and its previous implementation agree on each.
	static let trickyInputs: [String] = [
		"",
		" ",
		"plain text with no tags at all",
		"plain text — with “unicode” 😀 and no tags",
		"<",
		">",
		"<>",
		"< >",
		"a < b",
		"a <3 b",
		"ends with <",
		"ends with <p",
		"ends with </",
		"<p>Story</p><img src=x onerror=alert(1) ",
		"<p>Story</p><script src=https://evil.example/x.js",
		"<p>Story</p></p ",
		"<p>Story</p><a title=\"><script>alert(1)</script>",
		"<p>Story</p><!-- <script>alert(1)</script>",
		"<!-- unclosed comment",
		"<!---->after",
		"<!-->after",
		"<!--->after",
		"<!-- a --><!-- b --!><p>c</p>",
		"<!-- x --!><p>Story</p>",
		"<!DOCTYPE html><p>doc</p>",
		"<?xml version=\"1.0\"?><p>xml</p>",
		"<![CDATA[ x ]]><p>cdata</p>",
		"<p>1 < 2 and 6\" wide</p><img src=x onerror=alert(1)><script>alert(1)</script><em>after</em>",
		"<p>if x<y, don't panic.</p><p>More</p><a href=\"https://e.com/\">Unsubscribe</a>",
		"<script>a < 'b</script><p>Story</p><style>a <",
		"<script><script>nested</script>still blocked</script><p>after</p>",
		"<div><style>p{}</style><svg><svg></svg><p>in svg</p></svg><p>out</p></div>",
		"<SCRIPT>alert(1)</SCRIPT><P>Upper</P><IMG SRC=\"https://e.com/a.png\"><A HREF=\"https://e.com\">x</A>",
		"<script/>after self-closed script<p>kept</p>",
		"<style />x<p>y</p>",
		"< img src=\"https://e.com/a.png\">",
		"</ p>< /p>",
		"<p\tclass=x>tab</p>",
		"<p\nclass=x>newline</p>",
		"<a href=\"https://e.com/?q=a>b\" title='x>y'>quoted gt</a>",
		"<a title=\"unterminated>text</a><p>next</p>",
		"<a title='it\"s'>mixed</a>",
		"<a href=\"https://e.com/?a=1&amp;b=2&amp;amp;c=3\">entities</a>",
		"<a href=\"&#104;ttps://e.com/numeric\">numeric</a>",
		"<a href=\"&#x68;ttps://e.com/hex\">hex</a>",
		"<a href=\"javascript:alert(1)\">js</a><a href=\"JaVaScRiPt:alert(1)\">js2</a>",
		"<a href=\"java&#115;cript:alert(1)\">encoded js</a>",
		"<a href=\"data:text/html,<script>alert(1)</script>\">data</a>",
		"<a href=\" https://e.com/spaces \">spaces</a>",
		"<a href=relative/path>relative</a>",
		"<a href=//cdn.e.com/x>protocol relative</a>",
		"<img srcset=\"https://e.com/a.png 1x, javascript:alert(1) 2x, /b.png 3x\">",
		"<img data-src=\"/lazy.png\" data-srcset=\"/lazy@2x.png 2x\" src=\"\">",
		"<img data-lazy-src=\"/l.png\" data-original=\"/o.png\">",
		"<img alt=\"no source\">",
		"<img src=\"javascript:alert(1)\">",
		"<img src=x><img src=\"\"><img src=' '>",
		"<td width=\"600\" height=\"abc\" colspan=\"123456\" rowspan=2>cells</td>",
		"<img src=a.png loading=lazy decoding=sync><img src=b.png loading=auto decoding=bogus>",
		"<p onclick=\"x()\" onmouseover=y() title=\"t &amp; t\" aria-label='l'>handlers</p>",
		"<br><br/><br /></br><hr></hr><col></col>",
		"<p>é</p>ü<p>中</p>😀<p>👍🏽</p>e\u{301}<em>x</em>\u{301}",
		"é<",
		"😀<p",
		"<p>😀</p",
		"<a title=\"😀>\">emoji in attr</a>",
		"<a title=😀 href=https://e.com/😀>emoji unquoted</a>",
		"<p>\r\n</p>\r\n<p>crlf</p>",
		"\u{FEFF}<p>bom</p>",
		"<p>nul\u{0}char</p>",
		"   <p>  padded  </p>  \n\t",
		"<custom-element>custom</custom-element><x:y>ns</x:y>",
		"<p/>self closing p<a/>",
		"<a href=\"https://e.com/\" href=\"https://evil.com/\">dup</a>",
		"<img src=\"https://e.com/1.png\" src=\"https://e.com/2.png\">",
		"<blockquote cite=\"javascript:x\">q</blockquote><q cite=\"/r\">r</q>",
		"<<p>>double",
		"<p>a</p><!--x-->--><p>b</p>",
		"< ' < ' < ' <em>x</em>",
		"<a ' <b>x</b> <a ' <i>y</i>",
		String(repeating: "< ' ", count: 40) + "\" ><em>after</em><script>alert(1)</script>",
		String(repeating: "<a ' ", count: 40) + "><p>tail</p>",
		"<title>t</title><textarea><p>raw</p></textarea><p>after</p>",
		"<p>&nbsp;&amp;&lt;&gt;&#8217;</p>",
		"<a href=\"https://e.com/?x=&#9999999;\">bad numeric</a>",
		"<a href=\"https://e.com/?x=&#xD800;\">surrogate</a>",
		"<a href=\"https://e.com/&\">lone amp</a><a href=\"https://e.com/&;\">empty entity</a>",
		"<a href=\"https://e.com/?a=&amp;amp;amp;amp;amp;lt;\">deep</a>",
		"<img src=\"https://e.com/a.png\"/>",
		"<IMG/SRC=\"https://e.com/a.png\">",
		"<p =x>no name attr</p><p x=>empty</p><p x = \"spaced\">",
		"<a href = 'https://e.com/sq' >spaced eq</a>",
		"<table><tr><td scope=row datetime=2026 cite=https://e.com/c>x</td></tr></table>",
		// A combining mark or joiner fuses with the ASCII character before it,
		// and a prepended mark with the one after it, so neither is markup.
		"a <\u{301}p>combining after lt</p>",
		"<p\u{301}>combining in name</p>",
		"<p>x</p\u{301}><p>y</p>",
		"<p title=\"a\"\u{301} b\">combining after quote</p><em>z</em>",
		"<p title='a'\u{301}>q</p><em>z</em>",
		"<p>x>\u{301}y</p>",
		"<a href=\"https://e.com/\">x</a>\u{301}",
		"\u{600}<p>prepend before lt</p>",
		"<p>a</p>\u{600}<em>b</em>",
		"<p title=\u{600}\"x\">prepend before quote</p>",
		"<!--\u{301} comment -->after",
		"<!-\u{301}- comment -->after",
		"<!-- comment -\u{301}->after--><p>later</p>",
		"<!-- comment --\u{301}>after--><p>later</p>",
		"<!-- comment \u{600}-->after--><p>later</p>",
		"<!-- comment --!\u{301}>after--><p>later</p>",
		"<!-- 😀-->after",
		"<!-- a -->\u{301}after",
		"<\u{200D}p>zwj</p>",
		"<p>\u{200D}</p>",
		"<p>👨\u{200D}👩\u{200D}👧</p>👨\u{200D}<p>x</p>",
		"<p>🇺🇸</p>🇺<p>🇸</p>",
		"<p>\u{0915}\u{094D}<em>x</em>\u{0937}</p>",
		"< \u{301}p>space combining</p>",
		"<p\u{A0}class=x>nbsp in tag</p>",
		"<p\u{3000}title=\"x\">ideographic space</p>",
		"<\u{A0}p>nbsp before name</p>",
		"<p class=x\u{A0}>nbsp before gt</p>",
		"<p/\u{301}>slash combining</p>",
		"</\u{301}p>",
		"<!\u{301}doctype>",
		"<\u{212A}bd>kelvin</\u{212A}bd><p>after</p>",
		"<lin\u{212A} rel=x><p>kelvin link blocks</p>",
		"<bloc\u{212A}quote cite=\"https://e.com/\">kelvin blockquote</bloc\u{212A}quote>",
		"<İmg src=\"https://e.com/a.png\">",
		"<p\r\nclass=x>crlf in tag</p\r\n>",
		"<p>\r</p>\r<p>\n</p>",
		"<img alt=\"x\u{301}\" src=\"https://e.com/a.png\">",
		"<img alt=\"&quot;\u{301}&amp;\u{301}&lt;\u{301}\" src=\"https://e.com/a.png\">",
		"<img alt=\"&#x22;&#x301;\" src=\"https://e.com/a.png\">",
		"<a title=\"caf\u{E9} \u{2014} \u{201C}q\u{201D}\" href=\"https://e.com/caf\u{E9}\">non-ascii attr</a>",
		"<a href=\"https://e.com/?a=1&b=2\u{37E}\">greek question mark</a>",
		"<a href=\"https://e.com/?q=&amp\u{37E}x\">greek question mark entity</a>",
		"😀<p",
		"<p>x</p>😀",
		"<script>😀</script>😀<p>x</p>",
		"<p>a\u{0}<em>b</em></p>",
		// Attribute values whose first or last mark joins the quote around them.
		"<img src=\"https://e.com/a.png\" alt=\"&#769;\"><p>said \"hi\"</p>",
		"<a href=\"https://e.com/\" title=\"&#x301;x\">t</a> \"q\"",
		"<img src=\"https://e.com/a.png\" alt=\"x\u{600} \"><p>\"p\"</p>",
		"<img src=\"https://e.com/a.png\" alt=\" \u{200D}x&#1536;\">",
		"<img src=\"https://e.com/a.png\" alt=\"\u{301}\">",
	]
}
