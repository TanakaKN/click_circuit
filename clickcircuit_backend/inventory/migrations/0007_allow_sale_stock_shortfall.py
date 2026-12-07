from django.core.validators import MinValueValidator
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("inventory", "0006_stockmovement_client_event_id"),
    ]

    operations = [
        migrations.RemoveConstraint(
            model_name="branchstock",
            name="branch_stock_quantity_nonnegative",
        ),
        migrations.AlterField(
            model_name="branchstock",
            name="quantity",
            field=models.DecimalField(
                decimal_places=3, default=0, max_digits=12,
                validators=[MinValueValidator(-2)],
            ),
        ),
        migrations.AddConstraint(
            model_name="branchstock",
            constraint=models.CheckConstraint(
                condition=models.Q(quantity__gte=-2),
                name="branch_stock_quantity_minimum",
            ),
        ),
    ]
