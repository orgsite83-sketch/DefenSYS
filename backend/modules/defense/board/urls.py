from django.urls import path

from .views import DefenseBoardListView, DefenseBoardOperationsView


urlpatterns = [
    path('', DefenseBoardListView.as_view(), name='defense_board'),
    path('operations/', DefenseBoardOperationsView.as_view(), name='defense_board_operations'),
]
