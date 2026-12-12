
import uuid
from decimal import Decimal

from django.db import transaction
from django.db.models import Sum
from django.shortcuts import get_object_or_404
from django.utils import timezone

from rest_framework import status
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.models import AuditLog
from accounts.sqlite_transactions import retry_sqlite_transaction
from creditors.models import (
    Creditor,
    CreditTransaction,
    CreditorPayment,
    CreditorPaymentReversal,
)
from creditors.serializers import (
    CreditorCreateSerializer,
    CreditorUpdateSerializer,
    CreditSaleInputSerializer,
    CreditorPaymentInputSerializer,
    CreditorPaymentReversalInputSerializer,
    CreditorBalanceAdjustmentInputSerializer,
)
from sales.cash_book_models import CashAdjustment
from shops.models import Branch, BranchStaffAssignment, Shop
from shops.operating_hours import (
    transaction_timestamps,
    transaction_time_source,
    with_trusted_transaction_time,
)


def get_user_shop_context(user):
    """Return the user's active shop and assigned branch, if applicable."""

    if user.role == "shopowner":
        shops = user.owned_shops.filter(status=Shop.Status.ACTIVE)

        if shops.count() != 1:
            raise PermissionDenied(
                "Your account must have exactly one active shop."
            )

        return shops.first(), None

    if user.role in ("branchmanager", "teller"):
        assignment = (
            BranchStaffAssignment.objects
            .filter(
                user=user,
                status=BranchStaffAssignment.Status.ACTIVE,
                branch__status=Branch.Status.ACTIVE,
                branch__shop__status=Shop.Status.ACTIVE,
            )
            .select_related("branch", "branch__shop")
            .first()
        )

        if assignment is None:
            raise PermissionDenied(
                "You do not have an active branch assignment."
            )

        return assignment.branch.shop, assignment.branch

    raise PermissionDenied(
        "Your role cannot access creditor operations."
    )


def get_account_payload(creditor):
    return {
        "id": str(creditor.id),
        "shop_id": str(creditor.shop_id),
        "name": creditor.name,
        "phone": creditor.phone,
        "email": creditor.email,
        "address": creditor.address,
        "credit_limit": str(creditor.credit_limit),
        "outstanding_balance": str(creditor.outstanding_balance),
        "available_credit": str(creditor.available_credit),
        "active": creditor.active,
        "created_at": creditor.created_at,
        "updated_at": creditor.updated_at,
    }


def get_payment_history_payload(payment):
    reversals = list(payment.reversals.all())
    reversed_amount = sum(
        (reversal.amount for reversal in reversals),
        Decimal("0.00"),
    )
    return {
        "id": str(payment.id),
        "amount": str(payment.amount),
        "branch_id": str(payment.branch_id),
        "branch_name": payment.branch.name,
        "payment_method": payment.payment_method,
        "receipt_reference": payment.receipt_reference,
        "notes": payment.notes,
        "received_by": payment.received_by.username,
        "created_at": payment.server_accepted_at or payment.created_at,
        "occurred_at": payment.occurred_at,
        "client_created_at": payment.client_created_at,
        "server_accepted_at": payment.server_accepted_at,
        "timestamp_source": transaction_time_source(
            payment.client_created_at,
            payment.server_accepted_at,
            payment.created_at if payment.server_accepted_at is None else None,
        ),
        "reversed_amount": str(reversed_amount),
        "remaining_reversible_amount": str(payment.amount - reversed_amount),
        "reversals": [
            {
                "id": str(reversal.id),
                "reference": reversal.reference,
                "amount": str(reversal.amount),
                "reason": reversal.reason,
                "reversed_by": reversal.reversed_by.username,
                "created_at": reversal.occurred_at,
            }
            for reversal in reversals
        ],
    }


def get_branch_for_operation(branch_id, shop, assigned_branch):
    """Validate the branch and prevent staff crossing branch boundaries."""

    branch = get_object_or_404(
        Branch.objects.select_related("shop"),
        id=branch_id,
        shop=shop,
        status=Branch.Status.ACTIVE,
        shop__status=Shop.Status.ACTIVE,
    )

    if assigned_branch is not None and branch.id != assigned_branch.id:
        raise PermissionDenied(
            "You can record transactions only at your assigned branch."
        )

    return branch


class CreditorAccountListCreateView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        shop, _assigned_branch = get_user_shop_context(request.user)

        creditors = Creditor.objects.filter(shop=shop)
        if request.user.role != "shopowner":
            # Branch staff can see active accounts for POS workflows only.
            creditors = creditors.filter(active=True)
        creditors = creditors.order_by("name")

        return Response({
            "count": creditors.count(),
            "creditors": [
                get_account_payload(creditor)
                for creditor in creditors
            ],
        })

    @retry_sqlite_transaction
    def post(self, request):
        if request.user.role != "shopowner":
            raise PermissionDenied(
                "Only the shop owner can create creditor accounts."
            )

        shop, _assigned_branch = get_user_shop_context(request.user)

        serializer = CreditorCreateSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)

        credit_limit = serializer.validated_data.get(
            "credit_limit", Decimal("0.00")
        )

        if request.user.role != "shopowner" and credit_limit != 0:
            raise PermissionDenied(
                "Only the shop owner can set a creditor's credit limit."
            )

        with transaction.atomic():
            creditor = serializer.save(
                shop=shop,
                created_by=request.user,
            )

            AuditLog.objects.create(
                actor=request.user,
                action="creditor.created",
                target_type="Creditor",
                target_id=str(creditor.id),
                details={
                    "shop_id": str(shop.id),
                    "name": creditor.name,
                    "credit_limit": str(creditor.credit_limit),
                },
            )

        return Response(
            {
                "message": "Creditor account created successfully.",
                "creditor": get_account_payload(creditor),
            },
            status=status.HTTP_201_CREATED,
        )


class CreditorAccountDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def get_creditor(self, request, creditor_id):
        shop, _assigned_branch = get_user_shop_context(request.user)

        filters = {
            "id": creditor_id,
            "shop": shop,
        }
        if request.user.role != "shopowner":
            filters["active"] = True

        return get_object_or_404(Creditor, **filters)

    def get(self, request, creditor_id):
        creditor = self.get_creditor(request, creditor_id)

        transactions = with_trusted_transaction_time(
            creditor.transactions.select_related(
                "branch", "recorded_by", "stock_transfer"
            ).prefetch_related("stock_transfer__items")
        ).order_by("-_trusted_transaction_at")

        payments = with_trusted_transaction_time(
            creditor.payments.select_related(
                "branch", "received_by"
            ).prefetch_related("reversals__reversed_by")
        ).order_by("-_trusted_transaction_at")

        return Response({
            "creditor": get_account_payload(creditor),
            "transactions": [
                {
                    "id": str(item.id),
                    "type": item.transaction_type,
                    "type_display": item.get_transaction_type_display(),
                    "amount": str(item.amount),
                    "branch_id": str(item.branch_id),
                    "branch_name": item.branch.name,
                    "reference": item.reference,
                    "description": item.description,
                    "recorded_by": item.recorded_by.username,
                    "created_at": item._trusted_transaction_at,
                    "occurred_at": item.occurred_at,
                    "client_created_at": item.client_created_at,
                    "server_accepted_at": item.server_accepted_at,
                    "timestamp_source": transaction_time_source(
                        item.client_created_at,
                        item.server_accepted_at,
                        item.created_at
                        if item.server_accepted_at is None
                        else None,
                    ),
                    "stock_transfer": (
                        {
                            "reference": item.stock_transfer.reference,
                            "transfer_type": item.stock_transfer.transfer_type,
                            "source_branch": item.stock_transfer.source_branch_name,
                            "performed_by": item.stock_transfer.performed_by_username,
                            "reason": item.stock_transfer.reason,
                            "total_cost": str(item.stock_transfer.total_cost),
                            "balance_before": (
                                str(item.stock_transfer.creditor_balance_before)
                                if item.stock_transfer.creditor_balance_before is not None
                                else None
                            ),
                            "balance_after": (
                                str(item.stock_transfer.creditor_balance_after)
                                if item.stock_transfer.creditor_balance_after is not None
                                else None
                            ),
                            "items": [
                                {
                                    "product_name": transfer_item.product_name,
                                    "product_sku": transfer_item.product_sku,
                                    "quantity": str(transfer_item.quantity),
                                    "unit_cost_price": str(transfer_item.unit_cost_price),
                                    "total_cost": str(transfer_item.total_cost),
                                }
                                for transfer_item in item.stock_transfer.items.all()
                            ],
                        }
                        if item.stock_transfer_id else None
                    ),
                }
                for item in transactions
            ],
            "payments": [get_payment_history_payload(item) for item in payments],
        })

    @retry_sqlite_transaction
    def patch(self, request, creditor_id):
        if request.user.role != "shopowner":
            raise PermissionDenied(
                "Only the shop owner can edit creditor accounts "
                "or change credit limits."
            )

        creditor = self.get_creditor(request, creditor_id)

        serializer = CreditorUpdateSerializer(
            creditor,
            data=request.data,
            partial=True,
        )
        serializer.is_valid(raise_exception=True)

        previous_values = {
            field: getattr(creditor, field)
            for field in serializer.validated_data
        }

        # Do not deactivate an account while money is still owed.
        if serializer.validated_data.get("active") is False:
            if creditor.outstanding_balance > Decimal("0.00"):
                return Response(
                    {
                        "error": (
                            "A creditor account with an outstanding "
                            "balance cannot be deactivated."
                        ),
                        "outstanding_balance": str(
                            creditor.outstanding_balance
                        ),
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )

        # Do not lower a limit below the amount currently owed.
        new_limit = serializer.validated_data.get(
            "credit_limit", creditor.credit_limit
        )
        if new_limit < creditor.outstanding_balance:
            return Response(
                {
                    "error": (
                        "The credit limit cannot be lower than the "
                        "current outstanding balance."
                    ),
                    "outstanding_balance": str(
                        creditor.outstanding_balance
                    ),
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        with transaction.atomic():
            creditor = serializer.save()

            AuditLog.objects.create(
                actor=request.user,
                action="creditor.updated",
                target_type="Creditor",
                target_id=str(creditor.id),
                details={
                    "shop_id": str(creditor.shop_id),
                    "previous_values": {
                        key: str(value)
                        for key, value in previous_values.items()
                    },
                    "updated_values": {
                        key: str(value)
                        for key, value in serializer.validated_data.items()
                    },
                },
            )

        return Response({
            "message": "Creditor account updated successfully.",
            "creditor": get_account_payload(creditor),
        })


    @retry_sqlite_transaction
    def delete(self, request, creditor_id):
        if request.user.role != "shopowner":
            raise PermissionDenied(
                "Only the shop owner can archive creditor accounts."
            )

        with transaction.atomic():
            creditor = self.get_creditor(request, creditor_id)
            outstanding = creditor.outstanding_balance

            if outstanding > Decimal("0.00"):
                return Response(
                    {
                        "error": (
                            "This account still has an outstanding balance. "
                            "Settle the balance before archiving it."
                        ),
                        "outstanding_balance": str(outstanding),
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )

            if not creditor.active:
                return Response(
                    {"message": "Creditor account is already archived."},
                    status=status.HTTP_200_OK,
                )

            creditor.active = False
            creditor.save(update_fields=["active", "updated_at"])

            AuditLog.objects.create(
                actor=request.user,
                action="creditor.archived",
                target_type="Creditor",
                target_id=str(creditor.id),
                details={
                    "shop_id": str(creditor.shop_id),
                    "name": creditor.name,
                    "outstanding_balance": str(outstanding),
                },
            )

        return Response({
            "message": (
                "Creditor account archived. Its transaction history "
                "has been preserved."
            ),
            "creditor": get_account_payload(creditor),
        })


class CreditSaleCreateView(APIView):
    permission_classes = [IsAuthenticated]

    @retry_sqlite_transaction
    def post(self, request):
        shop, assigned_branch = get_user_shop_context(request.user)

        serializer = CreditSaleInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data

        branch = get_branch_for_operation(
            data["branch_id"], shop, assigned_branch
        )

        with transaction.atomic():
            timestamps = transaction_timestamps(request.user)
            creditor = get_object_or_404(
                Creditor.objects.select_for_update(),
                id=data["creditor_id"],
                shop=shop,
                active=True,
            )

            outstanding = creditor.outstanding_balance
            available_credit = creditor.credit_limit - outstanding
            amount = data["amount"]

            if amount > available_credit:
                return Response(
                    {
                        "error": (
                            "This credit sale exceeds the creditor's "
                            "available credit."
                        ),
                        "credit_limit": str(creditor.credit_limit),
                        "outstanding_balance": str(outstanding),
                        "available_credit": str(available_credit),
                        "requested_amount": str(amount),
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )

            credit_transaction = CreditTransaction.objects.create(
                creditor=creditor,
                branch=branch,
                transaction_type=(
                    CreditTransaction.TransactionType.CREDIT_SALE
                ),
                amount=amount,
                reference=data.get("reference", ""),
                description=data.get("description", ""),
                recorded_by=request.user,
                **timestamps,
            )

            AuditLog.objects.create(
                actor=request.user,
                action="creditor.credit_sale",
                target_type="CreditTransaction",
                target_id=str(credit_transaction.id),
                details={
                    "creditor_id": str(creditor.id),
                    "shop_id": str(shop.id),
                    "branch_id": str(branch.id),
                    "amount": str(amount),
                    "reference": credit_transaction.reference,
                    "outstanding_before": str(outstanding),
                    "outstanding_after": str(outstanding + amount),
                    "customer_credit_used": str(min(max(Decimal("0.00"), -outstanding), amount)),
                },
            )

        return Response(
            {
                "message": "Credit sale recorded successfully.",
                "transaction_id": str(credit_transaction.id),
                "creditor": get_account_payload(creditor),
            },
            status=status.HTTP_201_CREATED,
        )


class CreditorBalanceAdjustmentView(APIView):
    """Shop-owner-only, auditable balance adjustments."""

    permission_classes = [IsAuthenticated]

    @retry_sqlite_transaction
    def post(self, request, creditor_id):
        if request.user.role != "shopowner":
            raise PermissionDenied(
                "Only the shop owner can manually adjust creditor balances."
            )

        shop, assigned_branch = get_user_shop_context(request.user)
        serializer = CreditorBalanceAdjustmentInputSerializer(
            data=request.data
        )
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data

        branch = get_branch_for_operation(
            data["branch_id"], shop, assigned_branch
        )

        with transaction.atomic():
            timestamps = transaction_timestamps(request.user)
            creditor = get_object_or_404(
                Creditor.objects.select_for_update(),
                id=creditor_id,
                shop=shop,
                active=True,
            )
            outstanding_before = creditor.outstanding_balance
            amount = data["amount"]
            adjustment_type = data["adjustment_type"]

            if (
                adjustment_type == "decrease"
                and amount > outstanding_before
            ):
                return Response(
                    {
                        "error": (
                            "A balance reduction cannot exceed the "
                            "current outstanding balance."
                        ),
                        "outstanding_balance": str(outstanding_before),
                        "requested_adjustment": str(amount),
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )

            transaction_type = (
                CreditTransaction.TransactionType.DEBIT_ADJUSTMENT
                if adjustment_type == "increase"
                else CreditTransaction.TransactionType.CREDIT_ADJUSTMENT
            )

            credit_transaction = CreditTransaction.objects.create(
                creditor=creditor,
                branch=branch,
                transaction_type=transaction_type,
                amount=amount,
                reference=data.get("reference", ""),
                description=data["reason"].strip(),
                recorded_by=request.user,
                **timestamps,
            )
            outstanding_after = creditor.outstanding_balance

            AuditLog.objects.create(
                actor=request.user,
                action="creditor.balance_adjusted",
                target_type="CreditTransaction",
                target_id=str(credit_transaction.id),
                details={
                    "shop_id": str(shop.id),
                    "creditor_id": str(creditor.id),
                    "branch_id": str(branch.id),
                    "adjustment_type": adjustment_type,
                    "transaction_type": transaction_type,
                    "amount": str(amount),
                    "reason": data["reason"].strip(),
                    "reference": credit_transaction.reference,
                    "outstanding_before": str(outstanding_before),
                    "outstanding_after": str(outstanding_after),
                },
            )

        return Response(
            {
                "message": "Creditor balance adjusted successfully.",
                "transaction_id": str(credit_transaction.id),
                "creditor": get_account_payload(creditor),
            },
            status=status.HTTP_201_CREATED,
        )


class CreditorPaymentCreateView(APIView):
    permission_classes = [IsAuthenticated]

    @retry_sqlite_transaction
    def post(self, request):
        shop, assigned_branch = get_user_shop_context(request.user)

        serializer = CreditorPaymentInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data

        branch = get_branch_for_operation(
            data["branch_id"], shop, assigned_branch
        )

        client_event_id = data.get("client_event_id")
        if client_event_id is not None:
            existing_payment = CreditorPayment.objects.filter(
                client_event_id=client_event_id,
            ).select_related("creditor").first()
            if existing_payment is not None:
                if (
                    existing_payment.creditor.shop_id != shop.id
                    or existing_payment.branch_id != branch.id
                    or existing_payment.creditor_id != data["creditor_id"]
                    or existing_payment.amount != data["amount"]
                    or existing_payment.payment_method != data["payment_method"]
                    or existing_payment.receipt_reference
                    != data.get("receipt_reference", "")
                    or existing_payment.notes != data.get("notes", "")
                ):
                    return Response(
                        {
                            "detail": (
                                "This request identifier was already used "
                                "with different payment details."
                            )
                        },
                        status=status.HTTP_409_CONFLICT,
                    )
                return Response(
                    {
                        "message": "Payment was already synchronized.",
                        "payment_id": str(existing_payment.id),
                        "creditor": get_account_payload(existing_payment.creditor),
                    },
                    status=status.HTTP_200_OK,
                )

        with transaction.atomic():
            creditor = get_object_or_404(
                Creditor.objects.select_for_update(),
                id=data["creditor_id"],
                shop=shop,
                active=True,
            )

            outstanding = creditor.outstanding_balance
            amount = data["amount"]

            timestamps = transaction_timestamps(
                request.user,
                data.get("client_created_at"),
                branch=branch,
            )
            payment = CreditorPayment.objects.create(
                creditor=creditor,
                client_event_id=client_event_id,
                **timestamps,
                branch=branch,
                amount=amount,
                payment_method=data["payment_method"],
                receipt_reference=data.get("receipt_reference", ""),
                notes=data.get("notes", ""),
                received_by=request.user,
            )

            AuditLog.objects.create(
                actor=request.user,
                action="creditor.payment_received",
                target_type="CreditorPayment",
                target_id=str(payment.id),
                details={
                    "creditor_id": str(creditor.id),
                    "shop_id": str(shop.id),
                    "branch_id": str(branch.id),
                    "amount": str(amount),
                    "payment_method": payment.payment_method,
                    "receipt_reference": payment.receipt_reference,
                    "outstanding_before": str(outstanding),
                    "outstanding_after": str(outstanding - amount),
                    "customer_credit_after": str(max(Decimal("0.00"), amount - outstanding)),
                },
            )

        return Response(
            {
                "message": "Creditor payment recorded successfully.",
                "payment_id": str(payment.id),
                "client_created_at": payment.client_created_at,
                "server_accepted_at": payment.server_accepted_at,
                "amount_applied_to_debt": str(min(amount, max(outstanding, Decimal("0.00")))),
                "customer_credit_after": str(max(Decimal("0.00"), amount - outstanding)),
                "creditor": get_account_payload(creditor),
            },
            status=status.HTTP_201_CREATED,
        )


class CreditorPaymentReverseView(APIView):
    permission_classes = [IsAuthenticated]

    @retry_sqlite_transaction
    def post(self, request, payment_id):
        if request.user.role != "shopowner":
            raise PermissionDenied(
                "Only the shop owner can reverse creditor payments."
            )
        shop, _assigned_branch = get_user_shop_context(request.user)
        serializer = CreditorPaymentReversalInputSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        data = serializer.validated_data

        with transaction.atomic():
            payment = get_object_or_404(
                CreditorPayment.objects.select_for_update().select_related(
                    "creditor", "branch"
                ),
                id=payment_id,
                creditor__shop=shop,
            )
            replay = CreditorPaymentReversal.objects.filter(
                client_event_id=data["client_event_id"],
            ).select_related("payment__creditor").first()
            if replay is not None:
                if replay.payment_id != payment.id:
                    return Response(
                        {"detail": "This request identifier was used for another payment."},
                        status=status.HTTP_409_CONFLICT,
                    )
                if (
                    replay.amount != data["amount"]
                    or replay.reason != data["reason"]
                ):
                    return Response(
                        {"detail": "This request identifier was already used with different reversal details."},
                        status=status.HTTP_409_CONFLICT,
                    )
                return Response(
                    {
                        "message": "Payment reversal was already recorded.",
                        "reversal": self._payload(replay),
                        "creditor": get_account_payload(payment.creditor),
                    },
                    status=status.HTTP_200_OK,
                )

            creditor = Creditor.objects.select_for_update().get(
                pk=payment.creditor_id, shop=shop,
            )
            already_reversed = (
                payment.reversals.aggregate(total=Sum("amount"))["total"]
                or Decimal("0.00")
            )
            remaining = payment.amount - already_reversed
            amount = data["amount"]
            if amount > remaining:
                return Response(
                    {
                        "detail": "The reversal exceeds the payment's remaining reversible amount.",
                        "remaining_reversible_amount": str(remaining),
                    },
                    status=status.HTTP_400_BAD_REQUEST,
                )

            now = transaction_timestamps(
                request.user,
                branch=payment.branch,
            )["server_accepted_at"]
            reversal = CreditorPaymentReversal.objects.create(
                payment=payment,
                original_payment_reference=(
                    payment.receipt_reference or str(payment.id)
                ),
                reference=f"CPR-{uuid.uuid4().hex[:16].upper()}",
                client_event_id=data["client_event_id"],
                amount=amount,
                reason=data["reason"],
                reversed_by=request.user,
                occurred_at=now,
            )
            if payment.payment_method == CreditorPayment.PaymentMethod.CASH:
                CashAdjustment.objects.create(
                    branch=payment.branch,
                    direction=CashAdjustment.Direction.OUT,
                    amount=amount,
                    reason=f"Creditor payment reversal {reversal.reference}",
                    recorded_by=request.user,
                    occurred_at=now,
                    server_accepted_at=now,
                )
            AuditLog.objects.create(
                actor=request.user,
                action="creditor.payment_reversed",
                target_type="CreditorPaymentReversal",
                target_id=str(reversal.id),
                details={
                    "shop_id": str(shop.id),
                    "creditor_id": str(creditor.id),
                    "branch_id": str(payment.branch_id),
                    "original_payment_id": str(payment.id),
                    "original_payment_reference": (
                        payment.receipt_reference or str(payment.id)
                    ),
                    "reversal_reference": reversal.reference,
                    "amount_reversed": str(amount),
                    "remaining_reversible_amount": str(remaining - amount),
                    "reason": reversal.reason,
                },
            )

        return Response(
            {
                "message": "Creditor payment reversal recorded.",
                "reversal": self._payload(reversal),
                "creditor": get_account_payload(creditor),
            },
            status=status.HTTP_201_CREATED,
        )

    @staticmethod
    def _payload(reversal):
        return {
            "id": str(reversal.id),
            "reference": reversal.reference,
            "payment_id": str(reversal.payment_id),
            "original_payment_reference": reversal.original_payment_reference,
            "amount": str(reversal.amount),
            "reason": reversal.reason,
            "reversed_by": reversal.reversed_by.username,
            "created_at": reversal.occurred_at,
        }
