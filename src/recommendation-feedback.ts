// Preserve the v18 event vocabulary. Only these server-generated metadata
// values narrow an event's scope. Clients cannot supply arbitrary metadata.
export const scopedFeedback = {
	hide_story: 'not_interested',
	already_known: 'not_interested',
	mute_source: 'not_interested',
	less_like_this: 'not_interested',
	more_analysis: 'more_like_this',
} as const;

export type Feedback = 'more_like_this' | 'not_interested' | keyof typeof scopedFeedback;

export function isFeedback(value: unknown): value is Feedback {
	return value === 'more_like_this' || value === 'not_interested'
		|| (typeof value === 'string' && Object.hasOwn(scopedFeedback, value));
}

export function scope(value: keyof typeof scopedFeedback): string {
	return JSON.stringify({ preference: value });
}
