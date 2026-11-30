"""End a user's refresh-token sessions (password change/reset, administrator reset)."""
from rest_framework_simplejwt.token_blacklist.models import BlacklistedToken, OutstandingToken


def revoke_refresh_tokens(user):
    """Blacklist every outstanding refresh token for the user. Returns how many were revoked.

    Access tokens already issued stay valid until they expire (JWT_ACCESS_TOKEN_HOURS), but
    none of them can be renewed afterwards.
    """
    tokens = OutstandingToken.objects.filter(user=user).exclude(blacklistedtoken__isnull=False)
    rows = [BlacklistedToken(token=token) for token in tokens]
    BlacklistedToken.objects.bulk_create(rows, ignore_conflicts=True)
    return len(rows)
