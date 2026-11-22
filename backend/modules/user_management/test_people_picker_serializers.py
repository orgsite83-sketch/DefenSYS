from django.contrib.auth import get_user_model
from django.test import SimpleTestCase
from rest_framework.test import APIRequestFactory

from defense.scheduler.serializers import PanelistOptionSerializer, SchedulePanelistSerializer
from defense.scheduler.models import SchedulePanelist
from student_teams.models import TeamMembership
from student_teams.serializers import AdviserOptionSerializer, TeamMemberSerializer
from user_management.academic_records.serializers import StudentOptionSerializer
from user_management.serializers import ManagedUserSerializer


class PeoplePickerPhotosTests(SimpleTestCase):
    """Directory projections need no database or file writes to expose photos."""

    def setUp(self):
        self.person = get_user_model()(id=42, username='FAC-42', first_name='Ana',
                                      last_name='Reyes', avatar='avatars/ana.png')

    def test_option_directories_expose_avatar_without_private_signature(self):
        for serializer in (StudentOptionSerializer, PanelistOptionSerializer, AdviserOptionSerializer):
            with self.subTest(serializer=serializer.__name__):
                context = {'adviser_capacities': {42: {'can_assign': True}}}
                data = serializer(self.person, context=context).data
                self.assertEqual(data['id'], 42)
                self.assertTrue(data['avatar'].endswith('/avatars/ana.png'))
                self.assertNotIn('e_signature', data)

    def test_missing_avatar_and_request_aware_media_urls(self):
        request = APIRequestFactory().get('/', HTTP_HOST='testserver')
        data = StudentOptionSerializer(self.person, context={'request': request}).data
        self.assertEqual(data['avatar'], 'http://testserver/media/avatars/ana.png')
        self.person.avatar = ''
        self.assertIsNone(PanelistOptionSerializer(self.person).data['avatar'])

    def test_avatar_fields_are_read_only_for_assignment_payloads(self):
        for serializer in (StudentOptionSerializer, PanelistOptionSerializer,
                           AdviserOptionSerializer, ManagedUserSerializer):
            with self.subTest(serializer=serializer.__name__):
                self.assertTrue(serializer().fields['avatar'].read_only)

    def test_existing_assignment_rows_project_the_related_user_photo(self):
        member = TeamMembership(student=self.person)
        panelist = SchedulePanelist(panelist=self.person)
        for serializer, instance in ((TeamMemberSerializer, member), (SchedulePanelistSerializer, panelist)):
            with self.subTest(serializer=serializer.__name__):
                self.assertTrue(serializer().fields['avatar'].read_only)
                value = serializer().fields['avatar'].get_attribute(instance)
                self.assertTrue(value.url.endswith('/avatars/ana.png'))
