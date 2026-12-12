from inventory.stock_adjustment_history import StockAdjustmentHistoryView
from inventory.receiving_history import StockReceivingHistoryView
from inventory.stock_history import ProductStockHistoryView
from inventory.stock_transfers import (
    StockTransferDetailView,
    StockTransferListCreateView,
)

from django.urls import path

from inventory.views import (
    BranchStockListView,
    ProductDeactivateView,
    ProductDetailView,
    ProductListCreateView,
    StockAdjustView,
    StockReceiveView,
)

urlpatterns = [
    path(
        "stock-transfers/",
        StockTransferListCreateView.as_view(),
        name="stock-transfer-list-create",
    ),
    path(
        "stock-transfers/<uuid:transfer_id>/",
        StockTransferDetailView.as_view(),
        name="stock-transfer-detail",
    ),
    path("stock/adjustment-history/", StockAdjustmentHistoryView.as_view(), name="stock-adjustment-history"),
    path("stock/receiving-history/", StockReceivingHistoryView.as_view(), name="stock-receiving-history"),
    path(
        "products/",
        ProductListCreateView.as_view(),
        name="product-list-create",
    ),
    path(
        "products/<uuid:product_id>/",
        ProductDetailView.as_view(),
        name="product-detail",
    ),
    path(
        "products/<uuid:product_id>/stock-history/",
        ProductStockHistoryView.as_view(),
        name="product-stock-history",
    ),
    path(
        "products/<uuid:product_id>/deactivate/",
        ProductDeactivateView.as_view(),
        name="product-deactivate",
    ),
    path(
        "stock/",
        BranchStockListView.as_view(),
        name="branch-stock-list",
    ),
    path(
        "stock/receive/",
        StockReceiveView.as_view(),
        name="stock-receive",
    ),
    path(
        "stock/adjust/",
        StockAdjustView.as_view(),
        name="stock-adjust",
    ),
]
