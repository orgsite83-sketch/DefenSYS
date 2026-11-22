from django.urls import include, path
from .pit_enrollment import PitLeadAcademicRecordsView, PitLeadEnrollmentSectionPreviewView
from .name_repairs import NameRepairPreviewView, NameRepairApplyView
from .external_evaluator_views import ExternalEvaluatorsView, ExternalEvaluatorDetailView, ExternalInvitationsView, ExternalInvitationDetailView
from .panelist_eligibility_views import PanelistPoolView, PanelistEligibilityRequestsView, PanelistEligibilityRequestReviewView

from .views import (
    AdminResetPasswordView,
    BulkImportUsersView,
    GuestCodeExchangeView,
    GuestCodeValidateView,
    GuestPanelistCodeDetailView,
    GuestPanelistCodeListCreateView,
    SectionInstructorAssignmentDetailView,
    SectionInstructorAssignmentView,
    PitLeadOfficialClassListImportView,
    PitLeadStudentImportView,
    UserAdviserAssignmentHistoryView,
    UserDetailView,
    UserESignatureView,
    UserListCreateView,
    UserRoleAssignmentHistoryView,
)


urlpatterns = [
    path('name-repair/preview/', NameRepairPreviewView.as_view(), name='name_repair_preview'),
    path('name-repair/apply/', NameRepairApplyView.as_view(), name='name_repair_apply'),
    path('panelist-pool/', PanelistPoolView.as_view(), name='panelist_pool'),
    path('external-evaluators/', ExternalEvaluatorsView.as_view(), name='external_evaluators'),
    path('external-evaluators/<int:evaluator_id>/', ExternalEvaluatorDetailView.as_view(), name='external_evaluator_detail'),
    path('external-invitations/', ExternalInvitationsView.as_view(), name='external_invitations'),
    path('external-invitations/<int:invitation_id>/', ExternalInvitationDetailView.as_view(), name='external_invitation_detail'),
    path('panelist-requests/', PanelistEligibilityRequestsView.as_view(), name='panelist_eligibility_requests'),
    path('panelist-requests/<int:request_id>/', PanelistEligibilityRequestReviewView.as_view(), name='panelist_eligibility_request_review'),
    path('academic-records/', include('user_management.academic_records.urls')),
    path('', UserListCreateView.as_view(), name='users'),
    path('bulk-import/', BulkImportUsersView.as_view(), name='users_bulk_import'),
    path('pit-lead/student-import/', PitLeadStudentImportView.as_view(), name='pit_lead_student_import'),
    path('pit-lead/academic-records/', PitLeadAcademicRecordsView.as_view(), name='pit_lead_academic_records'),
    path('pit-lead/academic-records/section-preview/', PitLeadEnrollmentSectionPreviewView.as_view(), name='pit_lead_section_preview'),
    path(
        'pit-lead/official-class-list-import/',
        PitLeadOfficialClassListImportView.as_view(),
        name='pit_lead_official_class_list_import',
    ),
    path('pit-instructors/', SectionInstructorAssignmentView.as_view(), name='pit_instructor_assignments'),
    path(
        'pit-instructors/<int:assignment_id>/',
        SectionInstructorAssignmentDetailView.as_view(),
        name='pit_instructor_assignment_detail',
    ),
    path('guest-codes/', GuestPanelistCodeListCreateView.as_view(), name='guest_codes'),
    path('guest-codes/<int:code_id>/', GuestPanelistCodeDetailView.as_view(), name='guest_code_detail'),
    path('guest-codes/exchange/', GuestCodeExchangeView.as_view(), name='guest_code_exchange'),
    path('guest-codes/validate/<str:code>/', GuestCodeValidateView.as_view(), name='guest_code_validate'),
    path('e-signature/', UserESignatureView.as_view(), name='user_e_signature'),
    path(
        '<int:user_id>/adviser-assignments/',
        UserAdviserAssignmentHistoryView.as_view(),
        name='user_adviser_assignments',
    ),
    path(
        '<int:user_id>/role-assignments/',
        UserRoleAssignmentHistoryView.as_view(),
        name='user_role_assignments',
    ),
    path(
        '<int:user_id>/reset-password/',
        AdminResetPasswordView.as_view(),
        name='admin_reset_password',
    ),
    path('<int:user_id>/', UserDetailView.as_view(), name='user_detail'),
]
