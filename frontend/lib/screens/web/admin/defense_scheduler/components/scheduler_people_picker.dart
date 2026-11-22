import 'package:defensys/widgets/pickers/people_picker.dart';
import 'package:defensys/widgets/pickers/person_row.dart';
import 'package:defensys/widgets/shadcn/defensys_shadcn_scope.dart';

/// Compatibility names for existing scheduler screens.
class SchedulerShadcnScope extends DefensysShadcnScope {
  const SchedulerShadcnScope({super.key, required super.child});
}

String schedulerPersonName(Map<String, dynamic> person) => personName(person);

class SchedulerPeoplePicker extends PeoplePicker {
  const SchedulerPeoplePicker({
    super.key,
    required super.people,
    required super.selected,
    required super.onChanged,
    required super.placeholder,
    super.searchPlaceholder,
    super.multiple = true,
    super.enabled,
    super.detailBuilder,
    super.emptyMessage,
    super.showClearButton,
  });
}
