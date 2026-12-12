import tempfile
import uuid
from pathlib import Path

from .settings import *

SECRET_KEY = "clickcircuit-disposable-test-key"
SHOP_PERMANENT_DELETION_ENABLED = True

test_database_path = (
    Path(tempfile.gettempdir())
    / f"clickcircuit-audit-{uuid.uuid4().hex}.sqlite3"
)
DATABASES["default"]["NAME"] = test_database_path.with_name(
    f"{test_database_path.stem}-development.sqlite3"
)
DATABASES["default"].setdefault("TEST", {})["NAME"] = test_database_path
