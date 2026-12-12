
from decimal import Decimal

from rest_framework import serializers

from inventory.models import BranchStock, Product
from shops.models import Branch


class ProductSerializer(serializers.ModelSerializer):
    class Meta:
        model = Product
        fields = [
            "id",
            "shop",
            "sku",
            "barcode",
            "name",
            "category",
            "description",
            "cost_price",
            "standard_price",
            "active",
            "created_at",
            "updated_at",
        ]
        read_only_fields = [
            "id",
            "shop",
            "created_at",
            "updated_at",
        ]

    def validate_sku(self, value):
        value = value.strip()

        if not value:
            raise serializers.ValidationError(
                "SKU cannot be empty."
            )

        return value

    def validate_name(self, value):
        value = value.strip()

        if not value:
            raise serializers.ValidationError(
                "Product name cannot be empty."
            )

        return value

    def validate_barcode(self, value):
        return value.strip()

    def validate_standard_price(self, value):
        if value < 0:
            raise serializers.ValidationError(
                "Standard price cannot be negative."
            )

        return value

    def validate_cost_price(self, value):
        if value is not None and value < 0:
            raise serializers.ValidationError(
                "Cost price cannot be negative."
            )

        return value

    def validate(self, attrs):
        request = self.context.get("request")
        if (
            request
            and request.user.role != "shopowner"
            and "cost_price" in attrs
        ):
            raise serializers.ValidationError({
                "cost_price": "Only the shop owner can edit cost prices."
            })

        shop = None

        if request and request.user.is_authenticated:
            user = request.user

            if user.role == "shopowner":
                shops = user.owned_shops.filter(status="active")

                if shops.count() == 1:
                    shop = shops.first()

            elif user.role in ("branchmanager", "teller"):
                from shops.models import BranchStaffAssignment

                assignment = (
                    BranchStaffAssignment.objects
                    .filter(
                        user=user,
                        status="active",
                        branch__status="active",
                        branch__shop__status="active",
                    )
                    .select_related("branch__shop")
                    .first()
                )

                if assignment:
                    shop = assignment.branch.shop

        if shop is None:
            raise serializers.ValidationError(
                "Your account does not have one active shop "
                "available for this operation."
            )

        sku = attrs.get(
            "sku",
            self.instance.sku if self.instance else None,
        )
        barcode = attrs.get(
            "barcode",
            self.instance.barcode if self.instance else "",
        )

        excluded_pk = self.instance.pk if self.instance else None

        if Product.objects.filter(
            shop=shop,
            sku=sku,
        ).exclude(pk=excluded_pk).exists():
            raise serializers.ValidationError({
                "sku": "This SKU already exists in this shop."
            })

        if barcode and Product.objects.filter(
            shop=shop,
            barcode=barcode,
        ).exclude(pk=excluded_pk).exists():
            raise serializers.ValidationError({
                "barcode": "This barcode already exists in this shop."
            })

        return attrs

    def to_representation(self, instance):
        data = super().to_representation(instance)
        request = self.context.get("request")
        if request and request.user.role != "shopowner":
            data.pop("cost_price", None)
        return data


class BranchStockSerializer(serializers.ModelSerializer):
    branch_name = serializers.CharField(
        source="branch.name",
        read_only=True,
    )
    branch_code = serializers.CharField(
        source="branch.code",
        read_only=True,
    )
    product_name = serializers.CharField(
        source="product.name",
        read_only=True,
    )
    product_sku = serializers.CharField(
        source="product.sku",
        read_only=True,
    )
    barcode = serializers.CharField(
        source="product.barcode",
        read_only=True,
    )
    standard_price = serializers.DecimalField(
        source="product.standard_price",
        max_digits=12,
        decimal_places=2,
        read_only=True,
    )

    class Meta:
        model = BranchStock
        fields = [
            "id",
            "branch",
            "branch_name",
            "branch_code",
            "product",
            "product_name",
            "product_sku",
            "barcode",
            "standard_price",
            "quantity",
            "updated_at",
        ]
        read_only_fields = fields


class StockReceiveSerializer(serializers.Serializer):
    client_event_id = serializers.UUIDField(required=False)
    client_created_at = serializers.DateTimeField(required=False)
    branch_id = serializers.UUIDField()
    product_id = serializers.UUIDField()
    quantity = serializers.DecimalField(
        max_digits=12,
        decimal_places=3,
        min_value=Decimal("0.001"),
    )
    reference = serializers.CharField(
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

    def validate(self, attrs):
        request = self.context.get("request")
        user = request.user

        if user.role != "shopowner":
            raise serializers.ValidationError(
                "Only the shop owner can receive stock."
            )

        assignment = None

        if user.role == "shopowner":
            shops = user.owned_shops.filter(status="active")

            if shops.count() != 1:
                raise serializers.ValidationError(
                    "Your account must have exactly one active shop."
                )

            shop = shops.first()

        else:
            from shops.models import BranchStaffAssignment

            assignment = (
                BranchStaffAssignment.objects
                .filter(
                    user=user,
                    status="active",
                    branch__status="active",
                    branch__shop__status="active",
                )
                .select_related("branch__shop")
                .first()
            )

            if assignment is None:
                raise serializers.ValidationError(
                    "You do not have an active branch assignment."
                )

            shop = assignment.branch.shop

        try:
            branch = Branch.objects.get(
                id=attrs["branch_id"],
                shop=shop,
                status="active",
            )
        except Branch.DoesNotExist:
            raise serializers.ValidationError({
                "branch_id": (
                    "The branch is not active or does not "
                    "belong to your shop."
                )
            })

        try:
            product = Product.objects.get(
                id=attrs["product_id"],
                shop=shop,
                active=True,
            )
        except Product.DoesNotExist:
            raise serializers.ValidationError({
                "product_id": (
                    "The product is not active or does not "
                    "belong to your shop."
                )
            })

        if (
            user.role == "branchmanager"
            and branch.id != assignment.branch.id
        ):
            raise serializers.ValidationError({
                "branch_id": (
                    "Branch managers can receive stock only "
                    "at their assigned branch."
                )
            })

        attrs.update({
            "branch": branch,
            "product": product,
            "shop": shop,
        })

        return attrs


class StockAdjustSerializer(serializers.Serializer):
    """Validate a shop owner's target quantity for a branch."""

    client_event_id = serializers.UUIDField(required=False)
    client_created_at = serializers.DateTimeField(required=False)
    branch_id = serializers.UUIDField()
    product_id = serializers.UUIDField()
    quantity = serializers.DecimalField(
        max_digits=12,
        decimal_places=3,
        min_value=Decimal("0"),
    )
    reference = serializers.CharField(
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

    def validate(self, attrs):
        request = self.context.get("request")
        user = request.user

        if user.role != "shopowner":
            raise serializers.ValidationError(
                "Only the shop owner can adjust branch stock quantities."
            )

        shops = user.owned_shops.filter(status="active")

        if shops.count() != 1:
            raise serializers.ValidationError(
                "Your account must have exactly one active shop."
            )

        shop = shops.first()

        try:
            branch = Branch.objects.get(
                id=attrs["branch_id"],
                shop=shop,
                status="active",
            )
        except Branch.DoesNotExist:
            raise serializers.ValidationError({
                "branch_id": (
                    "The branch is not active or does not "
                    "belong to your shop."
                )
            })

        try:
            product = Product.objects.get(
                id=attrs["product_id"],
                shop=shop,
                active=True,
            )
        except Product.DoesNotExist:
            raise serializers.ValidationError({
                "product_id": (
                    "The product is not active or does not "
                    "belong to your shop."
                )
            })

        attrs.update({
            "branch": branch,
            "product": product,
            "shop": shop,
        })

        return attrs
