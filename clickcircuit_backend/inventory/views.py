
from decimal import Decimal

from django.db import transaction
from django.shortcuts import get_object_or_404

from rest_framework import generics, serializers, status
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response

from accounts.models import AuditLog
from accounts.sqlite_transactions import retry_sqlite_transaction
from inventory.models import BranchStock, Product, StockMovement
from inventory.serializers import (
    BranchStockSerializer,
    ProductSerializer,
    StockAdjustSerializer,
    StockReceiveSerializer,
)
from shops.models import Branch, BranchStaffAssignment, Shop
from shops.operating_hours import transaction_timestamps


def _existing_stock_movement(
    *,
    event_id,
    user,
    branch,
    product,
    movement_type,
    quantity,
    reference,
    notes,
):
    if event_id is None:
        return None

    movement = (
        StockMovement.objects.select_related("branch_stock")
        .filter(client_event_id=event_id)
        .first()
    )
    if movement is None:
        return None

    same_request = (
        movement.performed_by_id == user.id
        and movement.branch_stock.branch_id == branch.id
        and movement.branch_stock.product_id == product.id
        and movement.movement_type == movement_type
        and movement.reference == reference
        and movement.notes == notes
    )
    if movement_type == StockMovement.MovementType.RECEIVED:
        same_request = (
            same_request and movement.quantity_change == quantity
        )
    else:
        same_request = same_request and movement.quantity_after == quantity

    if not same_request:
        raise serializers.ValidationError({
            "client_event_id": (
                "This request identifier was already used for a different "
                "stock operation."
            )
        })
    return movement


def _stock_movement_response(movement, *, already_recorded=False):
    stock = movement.branch_stock
    return Response(
        {
            "detail": (
                "Stock operation was already recorded."
                if already_recorded
                else "Stock operation recorded successfully."
            ),
            "stock": BranchStockSerializer(stock).data,
            "movement": {
                "id": str(movement.id),
                "type": movement.movement_type,
                "quantity_change": str(movement.quantity_change),
                "quantity_before": str(movement.quantity_before),
                "quantity_after": str(movement.quantity_after),
                "performed_by": movement.performed_by.username,
                "created_at": movement.created_at,
                "client_created_at": movement.client_created_at,
                "server_accepted_at": movement.server_accepted_at,
            },
        },
        status=status.HTTP_200_OK if already_recorded else status.HTTP_201_CREATED,
    )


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
        with transaction.atomic():
            Shop.objects.select_for_update().get(pk=shop.pk)
            transaction_timestamps(user)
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

        shop = serializer.instance.shop
        with transaction.atomic():
            Shop.objects.select_for_update().get(pk=shop.pk)
            transaction_timestamps(user)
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

    @retry_sqlite_transaction
    def post(self, request, product_id):
        if request.user.role != "shopowner":
            raise PermissionDenied(
                "Only the shop owner can deactivate catalogue products."
            )

        with transaction.atomic():
            shop = self.get_user_shop()
            Shop.objects.select_for_update().get(pk=shop.pk)
            transaction_timestamps(request.user)
            product = get_object_or_404(
                self.get_queryset().select_for_update(),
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
    """Shop and branch scoped stock; tellers may only read their assigned branch."""
    serializer_class = BranchStockSerializer

    def get_queryset(self):
        user = self.request.user
        if user.role not in ('shopowner', 'branchmanager', 'teller'):
            raise PermissionDenied('Your role cannot access routine branch stock.')
        shop = self.get_user_shop()
        queryset = (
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
        if user.role == 'teller':
            assignment = (
                BranchStaffAssignment.objects
                .filter(
                    user=user,
                    status='active',
                    branch__status='active',
                    branch__shop=shop,
                )
                .select_related('branch')
                .first()
            )
            if assignment is None:
                raise PermissionDenied('You do not have an active branch assignment.')
            queryset = queryset.filter(branch=assignment.branch)
        elif user.role == 'branchmanager':
            assignment = (
                BranchStaffAssignment.objects
                .filter(
                    user=user,
                    status='active',
                    branch__status='active',
                    branch__shop=shop,
                )
                .select_related('branch')
                .first()
            )
            if assignment is None:
                raise PermissionDenied('You do not have an active branch assignment.')
            queryset = queryset.filter(branch=assignment.branch)
        return queryset


class StockReceiveView(generics.GenericAPIView):
    permission_classes = [IsAuthenticated]
    serializer_class = StockReceiveSerializer

    @retry_sqlite_transaction
    def post(self, request):
        user = request.user

        if user.role != "shopowner":
            raise PermissionDenied("Only the shop owner can receive stock.")

        serializer = self.get_serializer(data=request.data)
        serializer.is_valid(raise_exception=True)

        branch = serializer.validated_data["branch"]
        product = serializer.validated_data["product"]
        shop = serializer.validated_data["shop"]
        quantity = serializer.validated_data["quantity"]

        event_id = serializer.validated_data.get("client_event_id")
        reference = serializer.validated_data.get("reference", "")
        notes = serializer.validated_data.get("notes", "")
        existing = _existing_stock_movement(
            event_id=event_id,
            user=user,
            branch=branch,
            product=product,
            movement_type=StockMovement.MovementType.RECEIVED,
            quantity=quantity,
            reference=reference,
            notes=notes,
        )
        if existing is not None:
            return _stock_movement_response(existing, already_recorded=True)

        with transaction.atomic():
            Branch.objects.select_for_update().get(pk=branch.pk)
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
            timestamps = transaction_timestamps(
                user,
                serializer.validated_data.get("client_created_at"),
                branch=branch,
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
                reference=reference,
                notes=notes,
                performed_by=user,
                client_event_id=event_id,
                client_created_at=timestamps["client_created_at"],
                server_accepted_at=timestamps["server_accepted_at"],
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

        return _stock_movement_response(movement)


class StockAdjustView(generics.GenericAPIView):
    """
    Set a branch's total stock quantity and record the difference.
    Only the shop owner can perform this operation.
    """

    permission_classes = [IsAuthenticated]
    serializer_class = StockAdjustSerializer

    @retry_sqlite_transaction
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
        event_id = data.get("client_event_id")
        reference = data.get("reference", "")
        notes = data.get("notes", "")
        existing = _existing_stock_movement(
            event_id=event_id,
            user=request.user,
            branch=branch,
            product=product,
            movement_type=StockMovement.MovementType.ADJUSTMENT,
            quantity=target_quantity,
            reference=reference,
            notes=notes,
        )
        if existing is not None:
            return _stock_movement_response(existing, already_recorded=True)

        with transaction.atomic():
            Branch.objects.select_for_update().get(pk=branch.pk)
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
            timestamps = transaction_timestamps(
                request.user,
                data.get("client_created_at"),
                branch=branch,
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
                reference=reference,
                notes=notes,
                performed_by=request.user,
                client_event_id=event_id,
                client_created_at=timestamps["client_created_at"],
                server_accepted_at=timestamps["server_accepted_at"],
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
                    "reference": reference,
                    "notes": notes,
                    "movement_id": str(movement.id),
                },
            )

        return _stock_movement_response(movement)
