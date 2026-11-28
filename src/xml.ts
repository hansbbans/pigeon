/** Remove characters forbidden by XML 1.0 while preserving valid Unicode. */
export function stripInvalidXmlCharacters(value: string): string {
	// Unicode mode matches lone surrogates without removing paired emoji.
	return value.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\uD800-\uDFFF\uFFFE\uFFFF]/gu, '');
}

export function escapeXml(str: string): string {
	return stripInvalidXmlCharacters(str)
		.replace(/&/g, '&amp;')
		.replace(/</g, '&lt;')
		.replace(/>/g, '&gt;')
		.replace(/"/g, '&quot;')
		.replace(/'/g, '&apos;');
}

export function wrapCDATA(html: string): string {
	const safe = stripInvalidXmlCharacters(html).replace(/]]>/g, ']]]]><![CDATA[>');
	return `<![CDATA[${safe}]]>`;
}
