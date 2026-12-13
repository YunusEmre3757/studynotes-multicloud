"""Validates Microsoft Entra ID access tokens sent by the front end."""
import os

import jwt
from jwt import PyJWKClient

TENANT_ID = os.environ.get("ENTRA_TENANT_ID", "")
CLIENT_ID = os.environ.get("ENTRA_CLIENT_ID", "")
REQUIRED_SCOPE = "access_as_user"

_jwks = PyJWKClient(
    f"https://login.microsoftonline.com/{TENANT_ID}/discovery/v2.0/keys",
    cache_keys=True,
)


class AuthError(Exception):
    pass


def validate(auth_header: str | None) -> dict:
    """Return the token claims, or raise AuthError."""
    if not auth_header or not auth_header.lower().startswith("bearer "):
        raise AuthError("missing bearer token")
    token = auth_header.split(" ", 1)[1]
    try:
        key = _jwks.get_signing_key_from_jwt(token).key
        claims = jwt.decode(
            token,
            key,
            algorithms=["RS256"],
            audience=[CLIENT_ID, f"api://{CLIENT_ID}"],
            issuer=f"https://login.microsoftonline.com/{TENANT_ID}/v2.0",
        )
    except jwt.PyJWTError as exc:
        raise AuthError(f"invalid token: {exc}") from exc

    if REQUIRED_SCOPE not in claims.get("scp", "").split():
        raise AuthError("missing scope access_as_user")
    return claims
