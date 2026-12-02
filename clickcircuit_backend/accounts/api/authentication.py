from rest_framework.authentication import TokenAuthentication
from rest_framework.exceptions import AuthenticationFailed

from accounts.models import User


class ActiveRoleTokenAuthentication(TokenAuthentication):
    def authenticate_credentials(self, key):
        user, token = super().authenticate_credentials(key)
        if user.role == User.Role.BRANCH_MANAGER:
            raise AuthenticationFailed(
                "Branch Manager access has been retired. Contact your Shop Owner."
            )
        return user, token
