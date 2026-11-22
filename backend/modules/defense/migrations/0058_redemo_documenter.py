from django.conf import settings
from django.db import migrations, models
import django.db.models.deletion


class Migration(migrations.Migration):
    dependencies = [
        ('defense', '0057_defenseminutes_decision_draft'),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]

    # Existing appointments retain their actual history and legacy authority.
    # Administrators can assign a documenter to an open booking via reschedule.
    operations = [
        migrations.AddField(
            model_name='redemoappointment', name='documenter',
            field=models.ForeignKey(blank=True, null=True,
                on_delete=django.db.models.deletion.PROTECT,
                related_name='re_demo_documenter_assignments', to=settings.AUTH_USER_MODEL)),
        migrations.AddField(
            model_name='redemoappointment', name='recorded_by',
            field=models.ForeignKey(blank=True, null=True,
                on_delete=django.db.models.deletion.PROTECT,
                related_name='recorded_re_demos', to=settings.AUTH_USER_MODEL)),
    ]
