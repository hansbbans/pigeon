import { constantTimeEqual, sha256Hex } from './shared';
import { isWebSessionToken, verifyWebSessionToken } from './web-session';

export { constantTimeEqual };

const AUTH_PREFIX = 'GoogleLogin auth=pigeon/';

export function generateApiToken(password: string): Promise<string> {
	return sha256Hex(password);
}

export async function requireApiAuth(
	request: Request,
	password: string,
): Promise<Response | null> {
	// An unset password would otherwise make SHA-256("") a valid token.
	if (!password) {
		return new Response('Unauthorized', { status: 401 });
	}

	const auth = request.headers.get('Authorization');
	if (!auth?.startsWith(AUTH_PREFIX)) {
		return new Response('Unauthorized', { status: 401 });
	}

	const token = auth.slice(AUTH_PREFIX.length);
	const valid = isWebSessionToken(token)
		? await verifyWebSessionToken(token, password)
		: constantTimeEqual(token, await generateApiToken(password));
	return valid ? null : new Response('Unauthorized', { status: 401 });
}

/** The token a request authenticated with. Call only after requireApiAuth accepted it. */
export function presentedApiToken(request: Request): string {
	return (request.headers.get('Authorization') ?? '').slice(AUTH_PREFIX.length);
}
