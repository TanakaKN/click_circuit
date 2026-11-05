
import uuid

from django.contrib.auth import get_user_model
from django.db import IntegrityError, transaction
from django.utils import timezone

from rest_framework import status
from rest_framework.authentication import TokenAuthentication
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.models import AuditLog
from shops.models import (
    Branch,
    BranchStaffAssignment,
    BranchTransferRequest,
    Shop,
)

User = get_user_model()


def get_active_assignment(user):
    return (
        BranchStaffAssignment.objects.select_related(
            "branch",
            "branch__shop",
        )
        .filter(
            user=user,
            status=BranchStaffAssignment.Status.ACTIVE,
        )
        .first()
    )


def serialize_transfer(transfer):
    return {
        "id": str(transfer.id),
        "employee_id": transfer.employee_id,
        "employee_username": transfer.employee.username,
        "employee_role": transfer.employee.role,
        "current_branch_id": str(transfer.current_branch_id),
        "current_branch_name": transfer.current_branch.name,
        "destination_branch_id": str(transfer.destination_branch_id),
        "destination_branch_name": transfer.destination_branch.name,
        "shop_id": str(transfer.current_branch.shop_id),
        "requested_by_id": transfer.requested_by_id,
        "requested_by_username": transfer.requested_by.username,
        "status": transfer.status,
        "reviewed_by_id": transfer.reviewed_by_id,
        "reviewed_by_username": (
            transfer.reviewed_by.username
            if transfer.reviewed_by_id
            else None
        ),
        "reviewed_at": (
            transfer.reviewed_at.isoformat()
            if transfer.reviewed_at
            else None
        ),
        "decision_notes": transfer.decision_notes,
        "created_at": transfer.created_at.isoformat(),
        "updated_at": transfer.updated_at.isoformat(),
    }


class BranchTransferRequestListCreateView(APIView):
    authentication_classes = [TokenAuthentication]
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user

        if not user.is_active:
            return Response(
                {"detail": "Your account is inactive."},
                status=status.HTTP_403_FORBIDDEN,
            )

        if user.role == User.Role.SHOP_OWNER:
            transfers = BranchTransferRequest.objects.filter(
                current_branch__shop__owner=user,
            )

        elif user.role == User.Role.BRANCH_MANAGER:
            assignment = get_active_assignment(user)

            if (
                not assignment
                or assignment.branch.status != Branch.Status.ACTIVE
                or assignment.branch.shop.status != Shop.Status.ACTIVE
            ):
                return Response(
                    {"detail": "You need an active branch assignment."},
                    status=status.HTTP_403_FORBIDDEN,
                )

            transfers = BranchTransferRequest.objects.filter(
                current_branch=assignment.branch,
            )

        else:
            return Response(
                {
                    "detail": (
                        "Only shop owners and branch managers can "
                        "view transfer requests."
                    )
                },
                status=status.HTTP_403_FORBIDDEN,
            )

        transfers = transfers.select_related(
            "employee",
            "current_branch",
            "current_branch__shop",
            "destination_branch",
            "requested_by",
            "reviewed_by",
        )

        return Response(
            [serialize_transfer(item) for item in transfers],
            status=status.HTTP_200_OK,
        )

    def post(self, request):
        user = request.user

        if (
            not user.is_active
            or user.role != User.Role.BRANCH_MANAGER
        ):
            return Response(
                {"detail": "Only an active branch manager can request transfers."},
                status=status.HTTP_403_FORBIDDEN,
            )

        manager_assignment = get_active_assignment(user)

        if not manager_assignment:
            return Response(
                {"detail": "You do not have an active branch assignment."},
                status=status.HTTP_403_FORBIDDEN,
            )

        source_branch = manager_assignment.branch
        shop = source_branch.shop

        if (
            source_branch.status != Branch.Status.ACTIVE
            or shop.status != Shop.Status.ACTIVE
        ):
            return Response(
                {"detail": "Your current branch or shop is not active."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        employee_id = request.data.get("employee_id")
        destination_branch_id = request.data.get("destination_branch_id")

        if employee_id is None or not destination_branch_id:
            return Response(
                {
                    "detail": (
                        "Both employee_id and destination_branch_id "
                        "are required."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        # User primary keys are integers; branch primary keys are UUIDs.
        try:
            employee_pk = int(employee_id)
            if employee_pk <= 0:
                raise ValueError
        except (ValueError, TypeError, OverflowError):
            return Response(
                {"detail": "employee_id must be a valid user ID."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        try:
            destination_uuid = uuid.UUID(str(destination_branch_id))
        except (ValueError, TypeError, AttributeError):
            return Response(
                {
                    "detail": (
                        "destination_branch_id must be a valid branch UUID."
                    )
                },
                status=status.HTTP_400_BAD_REQUEST,
            )

        try:
            employee = User.objects.get(pk=employee_pk)
        except User.DoesNotExist:
            return Response(
                {"detail": "The specified employee does not exist."},
                status=status.HTTP_404_NOT_FOUND,
            )

        if (
            not employee.is_active
            or employee.role not in (
                User.Role.BRANCH_MANAGER,
                User.Role.TELLER,
            )
        ):
            return Response(
                {"detail": "This employee is inactive or ineligible."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        employee_assignment = get_active_assignment(employee)

        if (
            not employee_assignment
            or employee_assignment.branch_id != source_branch.id
        ):
            return Response(
                {
                    "detail": (
                        "The employee must be assigned to your current "
                        "branch."
                    )
                },
                status=status.HTTP_403_FORBIDDEN,
            )

        if (
            employee.role == User.Role.BRANCH_MANAGER
            and employee.pk != user.pk
        ):
            return Response(
                {
                    "detail": (
                        "A branch manager may request their own transfer, "
                        "but cannot request a transfer for another manager."
                    )
                },
                status=status.HTTP_403_FORBIDDEN,
            )

        try:
            destination = Branch.objects.select_related("shop").get(
                pk=destination_uuid,
            )
        except Branch.DoesNotExist:
            return Response(
                {"detail": "The destination branch does not exist."},
                status=status.HTTP_404_NOT_FOUND,
            )

        if destination.shop_id != shop.id:
            return Response(
                {"detail": "Transfers must stay within the same shop."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if (
            destination.status != Branch.Status.ACTIVE
            or destination.shop.status != Shop.Status.ACTIVE
        ):
            return Response(
                {"detail": "The destination branch and shop must be active."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if destination.id == source_branch.id:
            return Response(
                {"detail": "Choose a different destination branch."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        try:
            with transaction.atomic():
                transfer = BranchTransferRequest.objects.create(
                    employee=employee,
                    current_branch=source_branch,
                    destination_branch=destination,
                    requested_by=user,
                )

                AuditLog.objects.create(
                    actor=user,
                    action="branch_transfer_requested",
                    target_type="BranchTransferRequest",
                    target_id=str(transfer.id),
                    details={
                        "employee_id": employee.pk,
                        "source_branch_id": str(source_branch.id),
                        "destination_branch_id": str(destination.id),
                    },
                )
        except IntegrityError:
            return Response(
                {
                    "detail": (
                        "A pending transfer already exists for this "
                        "employee, or the request conflicts with a "
                        "database constraint."
                    )
                },
                status=status.HTTP_409_CONFLICT,
            )

        transfer = BranchTransferRequest.objects.select_related(
            "employee",
            "current_branch",
            "current_branch__shop",
            "destination_branch",
            "requested_by",
            "reviewed_by",
        ).get(pk=transfer.pk)

        return Response(
            {
                "detail": "Transfer request submitted for owner review.",
                "transfer": serialize_transfer(transfer),
            },
            status=status.HTTP_201_CREATED,
        )


class BranchTransferReviewView(APIView):
    authentication_classes = [TokenAuthentication]
    permission_classes = [IsAuthenticated]

    def post(self, request, transfer_id):
        user = request.user

        if (
            not user.is_active
            or user.role != User.Role.SHOP_OWNER
        ):
            return Response(
                {"detail": "Only an active shop owner can review transfers."},
                status=status.HTTP_403_FORBIDDEN,
            )

        decision = request.data.get("decision")
        decision_notes = request.data.get("decision_notes", "")

        if decision not in (
            BranchTransferRequest.Status.APPROVED,
            BranchTransferRequest.Status.REJECTED,
        ):
            return Response(
                {"detail": "decision must be 'approved' or 'rejected'."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if not isinstance(decision_notes, str):
            return Response(
                {"detail": "decision_notes must be text."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        try:
            with transaction.atomic():
                try:
                    # Lock only the transfer row, not nullable joined rows.
                    transfer = (
                        BranchTransferRequest.objects
                        .select_for_update(of=("self",))
                        .get(pk=transfer_id)
                    )
                except BranchTransferRequest.DoesNotExist:
                    return Response(
                        {"detail": "Transfer request not found."},
                        status=status.HTTP_404_NOT_FOUND,
                    )

                if transfer.current_branch.shop.owner_id != user.pk:
                    return Response(
                        {"detail": "This transfer belongs to another shop."},
                        status=status.HTTP_403_FORBIDDEN,
                    )

                if transfer.status != BranchTransferRequest.Status.PENDING:
                    return Response(
                        {"detail": "This transfer has already been reviewed."},
                        status=status.HTTP_409_CONFLICT,
                    )

                if decision == BranchTransferRequest.Status.APPROVED:
                    employee = User.objects.select_for_update().get(
                        pk=transfer.employee_id
                    )

                    if (
                        not employee.is_active
                        or employee.role not in (
                            User.Role.BRANCH_MANAGER,
                            User.Role.TELLER,
                        )
                    ):
                        return Response(
                            {"detail": "The employee is inactive or ineligible."},
                            status=status.HTTP_409_CONFLICT,
                        )

                    source = transfer.current_branch
                    destination = transfer.destination_branch

                    if (
                        source.status != Branch.Status.ACTIVE
                        or source.shop.status != Shop.Status.ACTIVE
                        or destination.status != Branch.Status.ACTIVE
                        or destination.shop.status != Shop.Status.ACTIVE
                        or source.shop_id != destination.shop_id
                    ):
                        return Response(
                            {
                                "detail": (
                                    "Both branches must be active and "
                                    "belong to the same active shop."
                                )
                            },
                            status=status.HTTP_409_CONFLICT,
                        )

                    assignment = (
                        BranchStaffAssignment.objects.select_for_update()
                        .filter(
                            user=employee,
                            status=BranchStaffAssignment.Status.ACTIVE,
                        )
                        .first()
                    )

                    if (
                        not assignment
                        or assignment.branch_id != transfer.current_branch_id
                    ):
                        return Response(
                            {
                                "detail": (
                                    "The employee's assignment has changed. "
                                    "This request is stale."
                                )
                            },
                            status=status.HTTP_409_CONFLICT,
                        )

                    assignment.status = BranchStaffAssignment.Status.INACTIVE
                    assignment.save(update_fields=["status", "updated_at"])

                    BranchStaffAssignment.objects.create(
                        user=employee,
                        branch=destination,
                        status=BranchStaffAssignment.Status.ACTIVE,
                    )

                transfer.status = decision
                transfer.reviewed_by = user
                transfer.reviewed_at = timezone.now()
                transfer.decision_notes = decision_notes.strip()
                transfer.save(
                    update_fields=[
                        "status",
                        "reviewed_by",
                        "reviewed_at",
                        "decision_notes",
                        "updated_at",
                    ]
                )

                AuditLog.objects.create(
                    actor=user,
                    action=(
                        "branch_transfer_approved"
                        if decision == BranchTransferRequest.Status.APPROVED
                        else "branch_transfer_rejected"
                    ),
                    target_type="BranchTransferRequest",
                    target_id=str(transfer.id),
                    details={
                        "employee_id": transfer.employee_id,
                        "source_branch_id": str(transfer.current_branch_id),
                        "destination_branch_id": str(
                            transfer.destination_branch_id
                        ),
                        "decision": decision,
                        "decision_notes": transfer.decision_notes,
                    },
                )

        except IntegrityError:
            return Response(
                {
                    "detail": (
                        "The transfer conflicts with the employee's "
                        "current assignment. Refresh and review the request."
                    )
                },
                status=status.HTTP_409_CONFLICT,
            )

        transfer = BranchTransferRequest.objects.select_related(
            "employee",
            "current_branch",
            "current_branch__shop",
            "destination_branch",
            "requested_by",
            "reviewed_by",
        ).get(pk=transfer.pk)

        return Response(
            {
                "detail": (
                    "Transfer approved."
                    if decision == BranchTransferRequest.Status.APPROVED
                    else "Transfer rejected."
                ),
                "transfer": serialize_transfer(transfer),
            },
            status=status.HTTP_200_OK,
        )
