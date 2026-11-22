from django.conf import settings
from django.db import migrations, models
import django.db.models.deletion


class Migration(migrations.Migration):
    dependencies = [
        ('academic_period_management', '0008_semester_ends_on_semester_starts_on_and_more'),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]
    operations = [migrations.CreateModel(
        name='SectionNamingPattern',
        fields=[
            ('year_level', models.CharField(blank=True, default='', max_length=20, primary_key=True, serialize=False)),
            ('pattern', models.CharField(default='BSIT-{year}{section}', max_length=80)),
            ('updated_at', models.DateTimeField(auto_now=True)),
            ('updated_by', models.ForeignKey(null=True, on_delete=django.db.models.deletion.SET_NULL,
                related_name='+', to=settings.AUTH_USER_MODEL)),
        ],
    )]
