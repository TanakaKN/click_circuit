
from django.contrib.auth import authenticate, get_user_model
from rest_framework import serializers

from shops.models import Branch, BranchStaffAssignment, Shop


User = get_user_model()


class LoginSerializer(serializers.Serializer):
    username = serializers.CharField(
        max_length=150,
        trim_whitespace=True,
    )
    password = serializers.CharField(
        write_only=True,
        trim_whitespace=False,
        style={"input_type": "password"},
    )

    def validate(self, attrs):
        user = authenticate(
            request=self.context.get("request"),
            username=attrs.get("username"),
            password=attrs.get("password"),
        )

        if user is None:
            raise serializers.ValidationError(
                "Invalid username or password."
            )

        if not user.is_active:
            raise serializers.ValidationError(
                "This account is inactive. Contact your administrator."
            )

        attrs["user"] = user
        return attrs


class FirstPasswordChangeSerializer(serializers.Serializer):
    username = serializers.CharField(max_length=150)
    current_password = serializers.CharField(
        write_only=True,
        trim_whitespace=False,
    )
    new_password = serializers.CharField(
        write_only=True,
        trim_whitespace=False,
    )
    confirm_password = serializers.CharField(
        write_only=True,
        trim_whitespace=False,
    )

    def validate(self, attrs):
        try:
            user = User.objects.get(username=attrs["username"])
        except User.DoesNotExist:
            raise serializers.ValidationError(
                "Invalid username or current password."
            )

        if (
            not user.is_active
            or not user.check_password(attrs["current_password"])
        ):
            raise serializers.ValidationError(
                "Invalid username or current password."
            )

        if not user.must_change_password:
            raise serializers.ValidationError(
                "A first-login password change is not required."
            )

        if attrs["new_password"] != attrs["confirm_password"]:
            raise serializers.ValidationError(
                {"confirm_password": "The passwords do not match."}
            )

        if attrs["current_password"] == attrs["new_password"]:
            raise serializers.ValidationError(
                {"new_password": "Choose a different password."}
            )

        attrs["user"] = user
        return attrs


class StaffCreateSerializer(serializers.Serializer):
    username = serializers.CharField(
        max_length=150,
        trim_whitespace=True,
    )
    first_name = serializers.CharField(
        max_length=150,
        required=False,
        allow_blank=True,
    )
    last_name = serializers.CharField(
        max_length=150,
        required=False,
        allow_blank=True,
    )
    email = serializers.EmailField(
        required=False,
        allow_blank=True,
    )
    role = serializers.ChoiceField(
        choices=[
            (User.Role.BRANCH_MANAGER, "Branch Manager"),
            (User.Role.TELLER, "Teller"),
        ]
    )
    branch_id = serializers.UUIDField()

    def validate_username(self, value):
        value = value.strip()

        if not value:
            raise serializers.ValidationError(
                "A username is required."
            )

        if User.objects.filter(username__iexact=value).exists():
            raise serializers.ValidationError(
                "This username is already taken."
            )

        return value

    def validate(self, attrs):
        request = self.context["request"]
        user = request.user
        role = attrs["role"]

        if user.role == User.Role.SHOP_OWNER:
            branch = (
                Branch.objects.select_related("shop")
                .filter(
                    id=attrs["branch_id"],
                    shop__owner=user,
                    shop__status=Shop.Status.ACTIVE,
                    status=Branch.Status.ACTIVE,
                )
                .first()
            )

            if branch is None:
                raise serializers.ValidationError({
                    "branch_id": (
                        "Choose an active branch belonging to your "
                        "active shop."
                    )
                })

        elif user.role == User.Role.BRANCH_MANAGER:
            if role != User.Role.TELLER:
                raise serializers.ValidationError({
                    "role": "Branch managers can create tellers only."
                })

            assignment = (
                BranchStaffAssignment.objects.select_related(
                    "branch",
                    "branch__shop",
                )
                .filter(
                    user=user,
                    status=BranchStaffAssignment.Status.ACTIVE,
                    branch__status=Branch.Status.ACTIVE,
                    branch__shop__status=Shop.Status.ACTIVE,
                )
                .first()
            )

            if assignment is None:
                raise serializers.ValidationError(
                    "You do not have an active branch assignment."
                )

            if str(attrs["branch_id"]) != str(assignment.branch_id):
                raise serializers.ValidationError({
                    "branch_id": (
                        "You can create tellers only in your assigned "
                        "branch."
                    )
                })

            branch = assignment.branch

        else:
            raise serializers.ValidationError(
                "You are not permitted to create staff accounts."
            )

        attrs["branch"] = branch
        return attrs
