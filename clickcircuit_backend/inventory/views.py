
from decimal import Decimal

from django.db import transaction
from django.shortcuts import get_object_or_404

from rest_framework import generics, status
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response

from accounts.models import AuditLog
from inventory.models import BranchStock, Product, StockMovement
from inventory.serializers import (
    BranchStockSerializer,
    ProductSerializer,
    StockAdjustSerializer,
    StockReceiveSerializer,
)
from shops.models import BranchStaffAssignment


class ProductAccessMixin:
    permission_classes = [IsAuthenticated]

    def get_user_shop(self):
        user = self.request.user

        if user.role == "platformadmin":
            raise PermissionDenied(
                "Platform admins manage shops, not routine inventory."
            )

        if user.role == "shopowner":
            shops = user.owned_shops.filter(status="active")

            if shops.count() != 1:
                raise PermissionDenied(
                    "Your account must have exactly one active shop "
                    "for this inventory operation."
                )

            return shops.first()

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
            raise PermissionDenied(
                "You do not have an active branch assignment."
            )

        return assignment.branch.shop

    def get_queryset(self):
        return Product.objects.filter(shop=self.get_user_shop())

    def perform_create(self, serializer):
        user = self.request.user

        if user.role != "shopowner":
            raise PermissionDenied(
                "Only the shop owner can create catalogue products."
            )

        shop = self.get_user_shop()
        product = serializer.save(shop=shop)

        AuditLog.objects.create(
            actor=user,
            action="product.created",
            target_type="Product",
            target_id=str(product.id),
            details={
                "shop_id": str(shop.id),
                "sku": product.sku,
                "name": product.name,
            },
        )

    def perform_update(self, serializer):
        user = self.request.user

        if user.role != "shopowner":
            raise PermissionDenied(
                "Only the shop owner can edit catalogue products."
            )

        product = serializer.save()

        AuditLog.objects.create(
            actor=user,
            action="product.updated",
            target_type="Product",
            target_id=str(product.id),
            details={
                "shop_id": str(product.shop_id),
                "sku": product.sku,
                "name": product.name,
            },
        )


class ProductListCreateView(
    ProductAccessMixin,
    generics.ListCreateAPIView,
):
    serializer_class = ProductSerializer

    def get_queryset(self):
        queryset = super().get_queryset()

        if self.request.method == "GET":
            return queryset.filter(active=True)

        return queryset


class ProductDetailView(
    ProductAccessMixin,
    generics.RetrieveUpdateAPIView,
):
    serializer_class = ProductSerializer
    lookup_field = "id"
    lookup_url_kwarg = "product_id"

    def get_queryset(self):
        queryset = super().get_queryset()

        if self.request.method == "GET":
            return queryset.filter(active=True)

        return queryset

    def perform_update(self, serializer):
        if "shop" in serializer.validated_data:
            raise PermissionDenied(
                "A product cannot be moved to another shop."
            )

        super().perform_update(serializer)


class ProductDeactivateView(
    ProductAccessMixin,
    generics.GenericAPIView,
):
    serializer_class = ProductSerializer

    def post(self, request, product_id):
        if request.user.role != "shopowner":
            raise PermissionDenied(
                "Only the shop owner can deactivate catalogue products."
            )

        product = get_object_or_404(
            self.get_queryset(),
            id=product_id,
        )

        if not product.active:
            return Response(
                {"detail": "Product is already inactive."},
                status=status.HTTP_200_OK,
            )

        product.active = False
        product.save(update_fields=["active", "updated_at"])

        AuditLog.objects.create(
            actor=request.user,
            action="product.deactivated",
            target_type="Product",
            target_id=str(product.id),
            details={
                "shop_id": str(product.shop_id),
                "sku": product.sku,
                "name": product.name,
            },
        )

        return Response(
            {"detail": "Product deactivated successfully."},
            status=status.HTTP_200_OK,
        )


class BranchStockListView(
    ProductAccessMixin,
    generics.ListAPIView,
):
    """All branches in the same shop are visible; this endpoint is read-only."""
    serializer_class = BranchStockSerializer

    def get_queryset(self):
        user = self.request.user
        if user.role not in ('shopowner', 'branchmanager', 'teller'):
            raise PermissionDenied('Your role cannot access routine branch stock.')
        shop = self.get_user_shop()
        return (
            BranchStock.objects.filter(
                branch__shop=shop,
                branch__shop__status='active',
                branch__status='active',
                product__shop=shop,
                product__active=True,
            )
            .select_related('branch', 'branch__shop', 'product')
            .order_by('branch__name', 'product__name')
        )


class StockReceiveView(generics.GenericAPIView):
    permission_classes = [IsAuthenticated]
    serializer_class = StockReceiveSerializer

    def post(self, request):
        user = request.user

        if user.role not in ("shopowner", "branchmanager"):
            raise PermissionDenied(
                "Only shop owners and branch managers can receive stock."
            )

        serializer = self.get_serializer(data=request.data)
        serializer.is_valid(raise_exception=True)

        branch = serializer.validated_data["branch"]
        product = serializer.validated_data["product"]
        shop = serializer.validated_data["shop"]
        quantity = serializer.validated_data["quantity"]

        if user.role == "branchmanager":
            assignment = (
                BranchStaffAssignment.objects
                .filter(
                    user=user,
                    status="active",
                    branch__status="active",
                    branch__shop=shop,
                    branch__shop__status="active",
                )
                .select_related("branch")
                .first()
            )

            if (
                assignment is None
                or assignment.branch_id != branch.id
            ):
                raise PermissionDenied(
                    "Branch managers can receive stock only at "
                    "their assigned branch."
                )

        with transaction.atomic():
            stock, _ = BranchStock.objects.get_or_create(
                branch=branch,
                product=product,
                defaults={"quantity": Decimal("0")},
            )

            stock = (
                BranchStock.objects
                .select_for_update()
                .get(pk=stock.pk)
            )

            quantity_before = stock.quantity
            quantity_after = quantity_before + quantity

            stock.quantity = quantity_after
            stock.save(update_fields=["quantity", "updated_at"])

            movement = StockMovement.objects.create(
                branch_stock=stock,
                movement_type=StockMovement.MovementType.RECEIVED,
                quantity_change=quantity,
                quantity_before=quantity_before,
                quantity_after=quantity_after,
                reference=serializer.validated_data.get(
                    "reference", ""
                ),
                notes=serializer.validated_data.get("notes", ""),
                performed_by=user,
            )

            AuditLog.objects.create(
                actor=user,
                action="stock.received",
                target_type="BranchStock",
                target_id=str(stock.id),
                details={
                    "shop_id": str(shop.id),
                    "branch_id": str(branch.id),
                    "branch_name": branch.name,
                    "product_id": str(product.id),
                    "product_name": product.name,
                    "quantity_received": str(quantity),
                    "quantity_before": str(quantity_before),
                    "quantity_after": str(quantity_after),
                    "movement_id": str(movement.id),
                },
            )

        return Response(
            {
                "detail": "Stock received successfully.",
                "stock": BranchStockSerializer(stock).data,
                "movement": {
                    "id": str(movement.id),
                    "type": movement.movement_type,
                    "quantity_change": str(
                        movement.quantity_change
                    ),
                    "quantity_before": str(
                        movement.quantity_before
                    ),
                    "quantity_after": str(
                        movement.quantity_after
                    ),
                    "performed_by": user.username,
                    "created_at": movement.created_at,
                },
            },
            status=status.HTTP_200_OK,
        )


class StockAdjustView(generics.GenericAPIView):
    """
    Set a branch's total stock quantity and record the difference.
    Only the shop owner can perform this operation.
    """

    permission_classes = [IsAuthenticated]
    serializer_class = StockAdjustSerializer

    def post(self, request):
        if request.user.role != "shopowner":
            raise PermissionDenied(
                "Only the shop owner can adjust branch stock quantities."
            )

        serializer = self.get_serializer(data=request.data)
        serializer.is_valid(raise_exception=True)

        data = serializer.validated_data
        branch = data["branch"]
        product = data["product"]
        shop = data["shop"]
        target_quantity = data["quantity"]

        with transaction.atomic():
            stock, _ = BranchStock.objects.get_or_create(
                branch=branch,
                product=product,
                defaults={"quantity": Decimal("0")},
            )

            stock = (
                BranchStock.objects
                .select_for_update()
                .get(pk=stock.pk)
            )

            quantity_before = stock.quantity
            quantity_change = target_quantity - quantity_before

            stock.quantity = target_quantity
            stock.save(update_fields=["quantity", "updated_at"])

            movement = StockMovement.objects.create(
                branch_stock=stock,
                movement_type=(
                    StockMovement.MovementType.ADJUSTMENT
                ),
                quantity_change=quantity_change,
                quantity_before=quantity_before,
                quantity_after=target_quantity,
                reference=data.get("reference", ""),
                notes=data.get("notes", ""),
                performed_by=request.user,
            )

            AuditLog.objects.create(
                actor=request.user,
                action="stock.adjusted",
                target_type="BranchStock",
                target_id=str(stock.id),
                details={
                    "shop_id": str(shop.id),
                    "branch_id": str(branch.id),
                    "branch_name": branch.name,
                    "product_id": str(product.id),
                    "product_name": product.name,
                    "quantity_before": str(quantity_before),
                    "quantity_change": str(quantity_change),
                    "quantity_after": str(target_quantity),
                    "reference": data.get("reference", ""),
                    "notes": data.get("notes", ""),
                    "movement_id": str(movement.id),
                },
            )

        return Response(
            {
                "detail": (
                    "Branch stock quantity updated successfully."
                ),
                "stock": BranchStockSerializer(stock).data,
                "movement": {
                    "id": str(movement.id),
                    "type": movement.movement_type,
                    "quantity_change": str(
                        movement.quantity_change
                    ),
                    "quantity_before": str(
                        movement.quantity_before
                    ),
                    "quantity_after": str(
                        movement.quantity_after
                    ),
                    "performed_by": request.user.username,
                    "created_at": movement.created_at,
                },
            },
            status=status.HTTP_200_OK,
        )
