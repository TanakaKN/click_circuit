import django.utils.timezone
from django.db import migrations, models
from django.db.models import F


def copy_existing_occurrence_times(apps, schema_editor):
    transaction = apps.get_model("creditors", "CreditTransaction")
    transaction.objects.update(occurred_at=F("created_at"))


class Migration(migrations.Migration):
    dependencies = [
        ("creditors", "0003_creditorpayment_occurred_at"),
    ]

    operations = [
        migrations.AddField(
            model_name="credittransaction",
            name="occurred_at",
            field=models.DateTimeField(
                db_index=True,
                default=django.utils.timezone.now,
            ),
        ),
        migrations.RunPython(
            copy_existing_occurrence_times,
            migrations.RunPython.noop,
        ),
    ]