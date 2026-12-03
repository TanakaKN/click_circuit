import logging
import sqlite3
import time
from functools import wraps

from django.db import OperationalError, connection, transaction
from rest_framework.exceptions import APIException


logger = logging.getLogger(__name__)
MAX_ATTEMPTS = 3


class RetryableDatabaseBusy(APIException):
    status_code = 503
    default_detail = (
        "The service is temporarily busy processing this request. "
        "Retry the same request."
    )
    default_code = "database_busy"


def _is_sqlite_lock_error(error):
    if connection.vendor != "sqlite":
        return False

    error_code = getattr(error, "sqlite_errorcode", None)
    if error_code is None:
        cause = error.__cause__
        error_code = getattr(cause, "sqlite_errorcode", None)
    if error_code is not None:
        return error_code & 0xFF in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED)

    message = str(error).lower()
    return any(
        phrase in message
        for phrase in (
            "database is locked",
            "database table is locked",
            "database schema is locked",
        )
    )


def _run_with_sqlite_lock_retry(operation):
    for attempt in range(MAX_ATTEMPTS):
        try:
            with transaction.atomic():
                return operation()
        except OperationalError as error:
            if not _is_sqlite_lock_error(error):
                raise
            if attempt == MAX_ATTEMPTS - 1:
                logger.warning("SQLite lock retries exhausted for database operation")
                raise RetryableDatabaseBusy() from error
            logger.warning(
                "Retrying SQLite database operation after transient lock "
                "(attempt %d/%d)",
                attempt + 1,
                MAX_ATTEMPTS,
            )
            time.sleep(0.05 * (2**attempt))


def retry_sqlite_transaction(view_method):
    """Retry a complete database-only API write after a rolled-back SQLite lock."""

    @wraps(view_method)
    def wrapped(*args, **kwargs):
        return _run_with_sqlite_lock_retry(
            lambda: view_method(*args, **kwargs)
        )

    return wrapped
