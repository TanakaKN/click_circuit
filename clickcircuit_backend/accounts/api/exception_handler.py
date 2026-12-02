import logging

from django.conf import settings
from rest_framework.response import Response
from rest_framework.views import exception_handler as default_exception_handler


logger = logging.getLogger("clickcircuit.api")


def api_exception_handler(exc, context):
    response = default_exception_handler(exc, context)
    if response is not None:
        return response

    view = context.get("view")
    view_name = view.__class__.__name__ if view is not None else "unknown"
    if settings.DEBUG:
        logger.error(
            "Unhandled exception in API view %s",
            view_name,
            exc_info=(type(exc), exc, exc.__traceback__),
        )
    else:
        logger.error(
            "Unhandled exception in API view %s (%s)",
            view_name,
            type(exc).__name__,
        )
    return Response(
        {"detail": "Something went wrong. Please try again or contact support."},
        status=500,
    )
