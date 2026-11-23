from django.urls import path
from .documenter_pool import DocumenterPoolView
from .redemo import ReDemoMinutesView
from .views import (
    MyDocumenterAssignmentsView,
    MinutesDetailView,
    MinutesSubmitView,
    MinutesDecisionCorrectionView,
    MinutesSignAdviserView,
    MinutesSignChairmanView,
    MinutesPdfView,
    MinutesPreviewView,
)

urlpatterns = [
    path('re-demos/<int:appointment_id>/', ReDemoMinutesView.as_view()),
    *[path('re-demos/<int:appointment_id>/' + action + '/', ReDemoMinutesView.as_view(action=action))
      for action in ('submit', 'sign-adviser', 'sign-chairman', 'preview', 'pdf')],
    path('documenter-pool/', DocumenterPoolView.as_view(), name='documenter_pool'),
    path('my-assignments/', MyDocumenterAssignmentsView.as_view(), name='my_documenter_assignments'),
    path('<int:schedule_id>/', MinutesDetailView.as_view(), name='minutes_detail'),
    path('<int:schedule_id>/submit/', MinutesSubmitView.as_view(), name='minutes_submit'),
    path('<int:schedule_id>/decision-correction/', MinutesDecisionCorrectionView.as_view(), name='minutes_decision_correction'),
    path('<int:schedule_id>/sign-adviser/', MinutesSignAdviserView.as_view(), name='minutes_sign_adviser'),
    path('<int:schedule_id>/sign-chairman/', MinutesSignChairmanView.as_view(), name='minutes_sign_chairman'),
    path('<int:schedule_id>/preview/', MinutesPreviewView.as_view(), name='minutes_preview'),
    path('<int:schedule_id>/pdf/', MinutesPdfView.as_view(), name='minutes_pdf'),
]
