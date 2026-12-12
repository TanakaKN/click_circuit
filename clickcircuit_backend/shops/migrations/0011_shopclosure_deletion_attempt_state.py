from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        ("shops", "0010_deletedshoparchive_closure_request_id_and_more"),
    ]

    operations = [
        migrations.AddField(
            model_name="shopclosurerequest",
            name="deletion_attempt_count",
            field=models.PositiveIntegerField(default=0),
        ),
        migrations.AddField(
            model_name="shopclosurerequest",
            name="deletion_last_attempt_at",
            field=models.DateTimeField(blank=True, null=True),
        ),
        migrations.AddField(
            model_name="shopclosurerequest",
            name="deletion_last_failure_category",
            field=models.CharField(blank=True, max_length=32),
        ),
    ]
