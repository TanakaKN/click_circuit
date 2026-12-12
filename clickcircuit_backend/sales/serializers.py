from decimal import Decimal

from rest_framework import serializers

from shops.operating_hours import transaction_time_source


class CheckoutItemInputSerializer(serializers.Serializer):
    product_id = serializers.UUIDField()
    quantity = serializers.DecimalField(
        max_digits=12, decimal_places=3, min_value=Decimal("0.001")
    )


class CheckoutInputSerializer(serializers.Serializer):
    client_event_id = serializers.UUIDField(required=False)
    client_created_at = serializers.DateTimeField(required=False)
    branch_id = serializers.UUIDField()
    payment_method = serializers.ChoiceField(choices=["cash", "credit"])
    items = CheckoutItemInputSerializer(many=True, allow_empty=False)
    amount_paid = serializers.DecimalField(
        max_digits=12,
        decimal_places=2,
        min_value=Decimal("0.00"),
        required=False,
        default=Decimal("0.00"),
    )
    creditor_id = serializers.UUIDField(required=False, allow_null=True)
    notes = serializers.CharField(required=False, allow_blank=True, default="")

    def validate(self, attrs):
        payment_method = attrs["payment_method"]
        amount_paid = attrs.get("amount_paid", Decimal("0.00"))
        creditor_id = attrs.get("creditor_id")

        if payment_method == "cash":
            if creditor_id:
                raise serializers.ValidationError({
                    "creditor_id": "Cash sales cannot be linked to a creditor."
                })
        else:
            if not creditor_id:
                raise serializers.ValidationError({
                    "creditor_id": "Select a creditor for a credit sale."
                })
            if amount_paid != Decimal("0.00"):
                raise serializers.ValidationError({
                    "amount_paid": "Credit sales do not accept cash paid at checkout."
                })

        product_ids = [item["product_id"] for item in attrs["items"]]
        if len(product_ids) != len(set(product_ids)):
            raise serializers.ValidationError({
                "items": "Each product must appear only once in the checkout list."
            })
        return attrs


class SaleItemOutputSerializer(serializers.Serializer):
    id = serializers.UUIDField()
    product_id = serializers.UUIDField()
    product_name = serializers.CharField()
    sku = serializers.CharField()
    quantity = serializers.DecimalField(max_digits=12, decimal_places=3)
    unit_price = serializers.DecimalField(max_digits=12, decimal_places=2)
    line_total = serializers.DecimalField(max_digits=12, decimal_places=2)


class SaleOutputSerializer(serializers.Serializer):
    id = serializers.UUIDField()
    receipt_number = serializers.CharField()
    shop_id = serializers.UUIDField()
    branch_id = serializers.UUIDField()
    branch_name = serializers.CharField(source="branch.name")
    cashier_username = serializers.CharField(source="cashier.username")
    payment_method = serializers.CharField()
    creditor_id = serializers.UUIDField(allow_null=True)
    creditor_name = serializers.CharField(source="creditor.name", allow_null=True)
    subtotal = serializers.DecimalField(max_digits=12, decimal_places=2)
    total = serializers.DecimalField(max_digits=12, decimal_places=2)
    amount_paid = serializers.DecimalField(max_digits=12, decimal_places=2)
    change_given = serializers.DecimalField(max_digits=12, decimal_places=2)
    status = serializers.CharField()
    created_at = serializers.SerializerMethodField()
    occurred_at = serializers.DateTimeField(read_only=True)
    client_created_at = serializers.DateTimeField(allow_null=True)
    server_accepted_at = serializers.DateTimeField(allow_null=True)
    timestamp_source = serializers.SerializerMethodField()
    items = SaleItemOutputSerializer(many=True)

    @staticmethod
    def get_timestamp_source(sale):
        return transaction_time_source(
            sale.client_created_at,
            sale.server_accepted_at,
            sale.created_at if sale.server_accepted_at is None else None,
        )

    @staticmethod
    def get_created_at(sale):
        return sale.server_accepted_at or sale.created_at
