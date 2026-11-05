
from django.contrib.auth import get_user_model
from rest_framework import serializers

from shops.models import Shop


User = get_user_model()


class ShopRegistrationSerializer(serializers.Serializer):
    shop_code = serializers.SlugField(max_length=50)
    shop_name = serializers.CharField(max_length=200)
    owner_username = serializers.CharField(max_length=150)
    phone = serializers.CharField(max_length=30, required=False, allow_blank=True)
    email = serializers.EmailField(required=False, allow_blank=True)
    address = serializers.CharField(required=False, allow_blank=True)

    def validate_shop_code(self, value):
        if Shop.objects.filter(code=value).exists():
            raise serializers.ValidationError(
                "This shop code is already registered."
            )
        return value

    def validate_owner_username(self, value):
        if User.objects.filter(username=value).exists():
            raise serializers.ValidationError(
                "This username is already taken. Choose another username."
            )
        return value

    def validate(self, attrs):
        attrs["shop_code"] = attrs["shop_code"].lower()
        attrs["owner_username"] = attrs["owner_username"].strip()

        if not attrs["owner_username"]:
            raise serializers.ValidationError(
                {"owner_username": "A username is required."}
            )

        return attrs
