
from decimal import Decimal

from rest_framework import serializers

from creditors.models import Creditor


class CreditorCreateSerializer(serializers.ModelSerializer):
    class Meta:
        model = Creditor
        fields = [
            "id",
            "name",
            "phone",
            "email",
            "address",
            "credit_limit",
            "active",
            "created_at",
            "updated_at",
        ]
        read_only_fields = [
            "id",
            "active",
            "created_at",
            "updated_at",
        ]

    def validate_name(self, value):
        value = value.strip()
        if not value:
            raise serializers.ValidationError(
                "Creditor name cannot be empty."
            )
        return value

    def validate_credit_limit(self, value):
        if value < Decimal("0.00"):
            raise serializers.ValidationError(
                "Credit limit cannot be negative."
            )
        return value


class CreditorUpdateSerializer(serializers.ModelSerializer):
    class Meta:
        model = Creditor
        fields = [
            "name",
            "phone",
            "email",
            "address",
            "credit_limit",
            "active",
        ]
        extra_kwargs = {
            "name": {"required": False},
            "phone": {"required": False},
            "email": {"required": False},
            "address": {"required": False},
            "credit_limit": {"required": False},
            "active": {"required": False},
        }

    def validate_name(self, value):
        value = value.strip()
        if not value:
            raise serializers.ValidationError(
                "Creditor name cannot be empty."
            )
        return value

    def validate_credit_limit(self, value):
        if value < Decimal("0.00"):
            raise serializers.ValidationError(
                "Credit limit cannot be negative."
            )
        return value


class CreditSaleInputSerializer(serializers.Serializer):
    creditor_id = serializers.UUIDField()
    branch_id = serializers.UUIDField()
    amount = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.01"),
    )
    reference = serializers.CharField(
        max_length=150,
        required=False,
        allow_blank=True,
        default="",
    )
    description = serializers.CharField(
        required=False,
        allow_blank=True,
        default="",
    )


class CreditorPaymentInputSerializer(serializers.Serializer):
    client_event_id = serializers.UUIDField(required=False)
    client_created_at = serializers.DateTimeField(required=False)
    creditor_id = serializers.UUIDField()
    branch_id = serializers.UUIDField()
    amount = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.01"),
    )
    payment_method = serializers.ChoiceField(
        choices=[
            ("cash", "Cash"),
            ("bank_transfer", "Bank transfer"),
            ("mobile_money", "Mobile money"),
            ("card", "Card"),
            ("other", "Other"),
        ],
        default="cash",
    )
    receipt_reference = serializers.CharField(
        max_length=150,
        required=False,
        allow_blank=True,
        default="",
    )
    notes = serializers.CharField(
        required=False,
        allow_blank=True,
        default="",
    )


class CreditorPaymentReversalInputSerializer(serializers.Serializer):
    client_event_id = serializers.UUIDField()
    amount = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.01"),
    )
    reason = serializers.CharField(
        max_length=1000,
        min_length=5,
        trim_whitespace=True,
    )

    def validate_reason(self, value):
        value = value.strip()
        if not value:
            raise serializers.ValidationError(
                "A reason is required to reverse a creditor payment."
            )
        return value


class CreditorBalanceAdjustmentInputSerializer(serializers.Serializer):
    branch_id = serializers.UUIDField()
    adjustment_type = serializers.ChoiceField(
        choices=[
            ("increase", "Increase outstanding balance"),
            ("decrease", "Decrease outstanding balance"),
        ]
    )
    amount = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.01"),
    )
    reason = serializers.CharField(
        max_length=1000,
        trim_whitespace=True,
    )
    reference = serializers.CharField(
        max_length=150,
        required=False,
        allow_blank=True,
        default="",
    )

    def validate_reason(self, value):
        value = value.strip()
        if not value:
            raise serializers.ValidationError(
                "A reason is required for every manual balance adjustment."
            )
        return value
