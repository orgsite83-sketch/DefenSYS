from django.db.models import Q
from rest_framework import serializers
from django.core.exceptions import ValidationError as DjangoValidationError
from django.db import transaction

from .models import DefenseStage, StageDeliverable, StageGradingConfig
from .readiness import stage_setup_readiness
from defense.deliverable_timing import validate_timing
from defense.configuration_locks import (
    DATA_REASON, REQUIREMENT_FIELDS, context_deletion_lock, context_history_lock,
    grade_configuration_lock, requirement_has_data, requirement_lock,
    shared_definitions_with_locks, validate_shared_changes, sync_shared_requirements,
)


class StageDeliverableSerializer(serializers.ModelSerializer):
    def to_representation(self, instance):
        from defense.deliverable_policy import faculty_review_definition
        from defense.template_files import template_metadata
        row = faculty_review_definition(super().to_representation(instance))
        return {**row, **requirement_lock(instance.defense_stage, row),
                'template': template_metadata(instance.defense_stage, instance.deliverable_id)}

    class Meta:
        model = StageDeliverable
        fields = [
            'id',
            'deliverable_id',
            'label',
            'deliverable_type',
            'required',
            'requirement_timing',
            'deadline_hours_before',
            'display_order',
            'archive_note',
            'archive_file_template',
            'is_restricted',
            'is_defense_material',
            'verdict_condition',
            'file_format',
            'file_policy',
        ]

    def validate_deliverable_id(self, value):
        stage = self.instance.defense_stage if self.instance else self.context.get('stage')
        if stage and stage.weekly_reporting.get('enabled') and value.strip() == 'WPR':
            raise serializers.ValidationError('WPR belongs to the managed weekly report collection.')
        if stage and stage.minutes_required and value.strip() == stage.minutes_deliverable_id:
            raise serializers.ValidationError('This number belongs to the system-generated signed-minutes record.')
        return value

    def validate_archive_file_template(self, value):
        if value:
            import re
            vars_found = re.findall(r'\{[a-zA-Z0-9_]+\}', value)
            if len(vars_found) > 3:
                raise serializers.ValidationError(
                    f'Archive naming template cannot exceed 3 dynamic variables (found {len(vars_found)}). Phone filenames have character limits.'
                )
        return value

    def validate(self, attrs):
        if self.instance:
            locked, reason = grade_configuration_lock(self.instance.defense_stage)
            if locked:
                raise serializers.ValidationError(reason)
            if requirement_has_data(self.instance.defense_stage, self.instance.deliverable_id,
                                    policy=self.instance.file_policy):
                if any(getattr(self.instance, key) != value for key, value in attrs.items()
                       if key in REQUIREMENT_FIELDS):
                    raise serializers.ValidationError(DATA_REASON)
        values = {name: getattr(self.instance, name) for name in (
            'deliverable_type', 'requirement_timing', 'deadline_hours_before')} if self.instance else {}
        values.update(attrs)
        attrs.update(validate_timing(values))
        stage = self.instance.defense_stage if self.instance else self.context.get('stage')
        policy = attrs.get('file_policy', self.instance.file_policy if self.instance else {})
        if policy.get('mode') == 'concepts' and not (stage and stage.concept_config.get('enabled')):
            raise serializers.ValidationError('Enable concept selection in this stage before configuring concept documents.')
        if stage and stage.concept_config.get('enabled'):
            from defense.document_policy import is_approved_concept
            original = self.instance.file_policy if self.instance else {}
            if (original or {}).get('purpose') == 'approved_concept' and not is_approved_concept({'file_policy': policy}):
                raise serializers.ValidationError('The required approved concept paper must retain its document purpose.')
            if is_approved_concept({'file_policy': policy}):
                attrs.update(required=True, deliverable_type='post', requirement_timing='scheduling')
            elif policy.get('mode') == 'concepts':
                attrs.update(required=True, deliverable_type='pre', requirement_timing='scheduling')
        return attrs


def check_stage_locked(stage, semester=None):
    return grade_configuration_lock(stage, semester)


def check_stage_structure_locked(stage, semester=None):
    locked, reason = check_stage_locked(stage, semester)
    if locked:
        return locked, reason
    from defense.scheduler.models import DefenseSchedule
    if DefenseSchedule.objects.filter(defense_stage=stage).exists():
        return True, 'Stage settings are protected because this stage has scheduled defenses.'
    return False, None


def stage_identity_locked(stage):
    from student_teams.models import TeamStageProgress
    return context_history_lock(stage)[0] or TeamStageProgress.all_objects.filter(
        defense_stage=stage).exclude(status=TeamStageProgress.STATUS_LOCKED).exists()


class DefenseStageSerializer(serializers.ModelSerializer):
    weekly_reporting = serializers.SerializerMethodField()

    def get_weekly_reporting(self, obj):
        from defense.weekly_reporting import policy_payload
        return policy_payload(obj)
    shared_deliverables = serializers.SerializerMethodField()

    def get_shared_deliverables(self, obj):
        return shared_definitions_with_locks(obj)
    # Keep the response key for older clients without exposing a retired mode.
    is_presentation_only = serializers.SerializerMethodField()
    system_deliverables = serializers.SerializerMethodField()
    previous_stage_id = serializers.SerializerMethodField()
    previous_stage_label = serializers.SerializerMethodField()
    previous_stage_code = serializers.SerializerMethodField()
    deliverables = StageDeliverableSerializer(many=True, read_only=True)
    deliverables_count = serializers.SerializerMethodField()
    is_officially_complete = serializers.SerializerMethodField()
    is_locked = serializers.SerializerMethodField()
    lock_reason = serializers.SerializerMethodField()
    structure_locked = serializers.SerializerMethodField()
    structure_lock_reason = serializers.SerializerMethodField()
    identity_locked = serializers.SerializerMethodField()
    can_delete = serializers.SerializerMethodField()
    endorsed_teams_count = serializers.SerializerMethodField()
    rubric_name = serializers.SerializerMethodField()
    rubric_info = serializers.SerializerMethodField()
    rubrics_count = serializers.SerializerMethodField()
    setup_readiness = serializers.SerializerMethodField()

    class Meta:
        model = DefenseStage
        fields = [
            'id',
            'label',
            'code',
            'display_order',
            'description',
            'is_active',
            'is_presentation_only',
            'concept_config',
            'revision_areas',
            'shared_deliverables',
            'qualifying_score',
            'score_carryover',
            'minutes_required',
            'weekly_reporting',
            'minutes_deliverable_id',
            'minutes_deliverable_label',
            'system_deliverables',
            'previous_stage_id',
            'previous_stage_label',
            'previous_stage_code',
            'deliverables',
            'deliverables_count',
            'rubric_name',
            'rubric_info',
            'rubrics_count',
            'setup_readiness',
            'is_officially_complete',
            'is_locked',
            'lock_reason',
            'structure_locked',
            'structure_lock_reason',
            'identity_locked',
            'can_delete',
            'endorsed_teams_count',
            'created_at',
            'updated_at',
        ]
        read_only_fields = [
            'code',
            'previous_stage_id',
            'previous_stage_label',
            'previous_stage_code',
            'deliverables',
            'deliverables_count',
            'rubric_name',
            'rubric_info',
            'rubrics_count',
            'setup_readiness',
            'is_officially_complete',
            'is_locked',
            'lock_reason',
            'endorsed_teams_count',
        ]

    @property
    def _facts(self):
        return self.context.get('stage_facts')

    def _term(self):
        """The pinned semester, else the active one, resolved once per request."""
        semester = self.context.get('semester')
        if semester:
            return semester
        if self._facts is not None:
            return self._facts.config_semester
        if not hasattr(self, '_active_term'):
            from academic_period_management.models import Semester
            self._active_term = Semester.objects.filter(is_active=True).first()
        return self._active_term

    def _get_stage_grading_config(self, obj):
        if self._facts is not None:
            return self._facts.configs.get(obj.pk)
        semester = self._term()
        if not semester:
            return None
        if not hasattr(self, '_config_cache'):
            self._config_cache = {}
        key = (obj.pk, semester.pk)
        if key not in self._config_cache:
            self._config_cache[key] = obj.grading_configs.filter(semester=semester).select_related(
                'panel_rubric', 'adviser_rubric', 'peer_rubric'
            ).first()
        return self._config_cache[key]

    def get_setup_readiness(self, obj):
        config = self._get_stage_grading_config(obj)
        semester = self.context.get('semester')
        if semester is None:
            semester = self._term()
        return stage_setup_readiness(obj, config, semester)

    def get_rubrics_count(self, obj):
        config = self._get_stage_grading_config(obj)
        if not config:
            return 0
        count = 0
        if config.panel_rubric_id:
            count += 1
        if config.adviser_rubric_id:
            count += 1
        if config.peer_rubric_id:
            count += 1
        return count

    def get_rubric_name(self, obj):
        config = self._get_stage_grading_config(obj)
        if not config:
            return None
        attached = []
        if config.panel_rubric:
            attached.append(f'Panel: {config.panel_rubric.name}')
        if config.adviser_rubric:
            attached.append(f'Adviser: {config.adviser_rubric.name}')
        if config.peer_rubric:
            attached.append(f'Peer: {config.peer_rubric.name}')
        
        if not attached:
            return None
        if len(attached) == 1:
            return attached[0]
        if len(attached) == 3:
            return 'All 3 Rubrics Attached'
        return f'{len(attached)}/3 Rubrics Attached'

    def get_rubric_info(self, obj):
        config = self._get_stage_grading_config(obj)
        if not config:
            return {
                'count': 0,
                'has_rubrics': False,
                'summary': 'None attached',
                'panel_rubric_name': None,
                'adviser_rubric_name': None,
                'peer_rubric_name': None,
            }

        panel_name = config.panel_rubric.name if config.panel_rubric else None
        adviser_name = config.adviser_rubric.name if config.adviser_rubric else None
        peer_name = config.peer_rubric.name if config.peer_rubric else None

        count = sum(1 for x in [panel_name, adviser_name, peer_name] if x is not None)

        if count == 0:
            summary = 'None attached'
        elif count == 3:
            summary = 'All 3 Rubrics Attached'
        elif count == 1 and panel_name:
            summary = f'Panel: {panel_name}'
        elif count == 1 and adviser_name:
            summary = f'Adviser: {adviser_name}'
        elif count == 1 and peer_name:
            summary = f'Peer: {peer_name}'
        else:
            summary = f'{count}/3 Rubrics Attached'

        return {
            'count': count,
            'has_rubrics': count > 0,
            'summary': summary,
            'panel_rubric_name': panel_name,
            'adviser_rubric_name': adviser_name,
            'peer_rubric_name': peer_name,
        }

    def get_deliverables_count(self, obj):
        return obj.deliverables.count() + int(obj.minutes_required) + int(bool(obj.weekly_reporting.get('enabled')))

    def get_system_deliverables(self, obj):
        from defense.minutes.requirements import minutes_definition
        from defense.template_files import template_metadata
        from defense.weekly_reporting import definition as weekly_definition
        definition = minutes_definition(obj)
        weekly = weekly_definition(obj)
        if weekly:
            weekly['template'] = template_metadata(obj, weekly['deliverable_id'])
        return ([definition] if definition else []) + ([weekly] if weekly else [])

    def get_is_officially_complete(self, obj):
        if not self._term():
            return False
        config = self._get_stage_grading_config(obj)
        return config.is_officially_complete if config else False

    def _lock_info(self, obj):
        if not hasattr(self, '_lock_cache'):
            self._lock_cache = {}
        if obj.pk not in self._lock_cache:
            self._lock_cache[obj.pk] = (self._facts.grade_lock(obj) if self._facts is not None
                else check_stage_locked(obj, self.context.get('semester')))
        return self._lock_cache[obj.pk]

    def get_is_locked(self, obj):
        return self._lock_info(obj)[0]

    def get_lock_reason(self, obj):
        return self._lock_info(obj)[1]

    def _structure_info(self, obj):
        if not hasattr(self, '_structure_cache'):
            self._structure_cache = {}
        if obj.pk not in self._structure_cache:
            self._structure_cache[obj.pk] = (self._facts.structure_lock(obj) if self._facts is not None
                else check_stage_structure_locked(obj, self.context.get('semester')))
        return self._structure_cache[obj.pk]

    def get_structure_locked(self, obj):
        return self._structure_info(obj)[0]

    def get_structure_lock_reason(self, obj):
        return self._structure_info(obj)[1]

    def get_identity_locked(self, obj):
        # Legacy submissions reference the stage by label. Preserve that link
        # without preventing its remaining setup before the first schedule.
        if self._facts is not None:
            return self._facts.identity_locked(obj)
        return stage_identity_locked(obj)

    def get_can_delete(self, obj):
        if self._facts is not None:
            return self._facts.can_delete(obj)
        from student_teams.models import TeamStageProgress
        from grading.grades.models import TeamGrade
        if (TeamStageProgress.all_objects.filter(defense_stage=obj).exists()
                or TeamGrade.all_objects.filter(defense_stage=obj).exists()):
            return False
        return not (check_stage_structure_locked(obj)[0] or context_deletion_lock(obj)[0])

    def get_endorsed_teams_count(self, obj):
        if self._facts is not None:
            return self._facts.endorsed[obj.pk]
        from student_teams.models import TeamStageProgress, StudentTeam
        semester = self._term()
        qs = TeamStageProgress.objects.filter(defense_stage=obj, status=TeamStageProgress.STATUS_READY)
        if semester:
            qs = qs.filter(semester=semester)
        count = qs.count()
        if count == 0 and semester:
            count = StudentTeam.objects.filter(semester=semester, ready_for_stage=obj.label).count()
        return count

    def get_previous_stage_id(self, obj):
        previous = self._previous_stage(obj)
        return previous.id if previous else None

    def get_previous_stage_label(self, obj):
        previous = self._previous_stage(obj)
        return previous.label if previous else None

    def get_previous_stage_code(self, obj):
        previous = self._previous_stage(obj)
        return previous.code if previous else None

    def _previous_stage(self, obj):
        stages = self.context.get('ordered_stages')
        if not stages:
            return None
        if not hasattr(self, '_stage_positions'):
            self._stage_positions = {stage.id: index for index, stage in enumerate(stages)}
        index = self._stage_positions.get(obj.id)
        return stages[index - 1] if index else None


    def get_is_presentation_only(self, obj):
        return False


class DefenseStageWriteSerializer(serializers.ModelSerializer):
    deliverables = serializers.ListField(
        child=serializers.DictField(),
        required=False,
        write_only=True,
    )

    class Meta:
        model = DefenseStage
        fields = ['label', 'code', 'display_order', 'description', 'is_active', 'is_presentation_only', 'concept_config', 'revision_areas', 'shared_deliverables', 'qualifying_score', 'score_carryover', 'minutes_required', 'minutes_deliverable_id', 'minutes_deliverable_label', 'weekly_reporting', 'deliverables']
        validators = []
        extra_kwargs = {
            'label': {'validators': []},
            'code': {'required': False, 'allow_blank': True, 'validators': []},
            'display_order': {'required': False},
            'description': {'required': False, 'allow_blank': True},
            'is_active': {'required': False},
            'is_presentation_only': {'required': False},
        }

    def validate_label(self, value):
        from .context import stages_for_semester
        from .grading_config import resolve_semester
        semester = self.context.get('semester') or (
            self.instance.setup_semester if self.instance else None) or resolve_semester()
        queryset = stages_for_semester(semester).filter(label__iexact=value.strip())
        if self.instance is not None:
            queryset = queryset.exclude(pk=self.instance.pk)
        if queryset.exists():
            raise serializers.ValidationError('A defense stage with this label already exists.')
        return value.strip()

    def validate_revision_areas(self, value):
        from .revision_policy import validate_revision_areas
        try:
            return validate_revision_areas(value)
        except DjangoValidationError as exc:
            raise serializers.ValidationError(exc.messages) from exc

    def validate_is_presentation_only(self, value):
        if value:
            raise serializers.ValidationError('Every defense stage uses student file submissions.')
        return False

    def validate_code(self, value):
        if value and value.strip():
            from .models import clean_custom_code
            code = clean_custom_code(value.strip())
            from .context import stages_for_semester
            queryset = stages_for_semester(self.context.get('semester')).filter(code__iexact=code)
            if self.instance is not None:
                queryset = queryset.exclude(pk=self.instance.pk)
            if queryset.exists():
                raise serializers.ValidationError('A defense stage with this code already exists.')
            return code
        return ''

    def validate_deliverables(self, value):
        if value is not None:
            for item in value:
                label = item.get('label', '')
                if isinstance(label, str):
                    label = label.strip()
                if not label:
                    raise serializers.ValidationError('Deliverable label cannot be blank.')
                item.update(validate_timing(item))
                from defense.document_policy import validate_file_policy
                try:
                    validate_file_policy(item.get('file_policy', {}))
                except DjangoValidationError as exc:
                    raise serializers.ValidationError(exc.messages) from exc
        return value

    def create(self, validated_data):
        weekly = validated_data.pop('weekly_reporting', None)
        deliverables_data = validated_data.pop('deliverables', [])
        from .grading_config import resolve_semester
        from .context import stages_for_semester
        semester = self.context.get('semester') or resolve_semester()
        validated_data['setup_semester'] = semester
        
        if not validated_data.get('display_order'):
            max_order = stages_for_semester(semester).order_by('-display_order').values_list('display_order', flat=True).first()
            validated_data['display_order'] = (max_order or 0) + 1
        
        stage = super().create(validated_data)
        if weekly is not None:
            from defense.weekly_reporting import save_configuration
            stage.weekly_reporting = save_configuration(stage, weekly)
            stage.save(update_fields=['weekly_reporting'])
        self._create_deliverables(stage, deliverables_data)
        self._sync_concept_grading(stage)
        return stage

    def _sync_concept_grading(self, stage):
        from grading.grades.evaluation_policy import concept_stage
        from .grading_config import get_or_create_stage_grading_config, resolve_semester
        if concept_stage(stage):
            semester = self.context.get('semester') or stage.setup_semester or resolve_semester()
            config = get_or_create_stage_grading_config(stage, semester)
            if config:
                config.save(update_fields=['panel_weight', 'adviser_weight', 'peer_weight', 'updated_at'])

    def validate(self, attrs):
        from defense.document_policy import validate_concept_config, with_concept_papers
        from defense.weekly_reporting import validate_configuration, WEEKLY_ID
        if 'weekly_reporting' in attrs:
            from .grading_config import resolve_semester
            semester = self.context.get('semester') or getattr(self.instance, 'setup_semester', None) or resolve_semester()
            attrs['weekly_reporting'] = validate_configuration(attrs['weekly_reporting'], stage=self.instance, semester=semester)
        if 'concept_config' in attrs and 'score_carryover' not in attrs:
            carryover = attrs['concept_config'].get('score_carryover')
            if carryover is not None:
                attrs['score_carryover'] = carryover
        cutoff = attrs.get('qualifying_score')
        if cutoff is not None and (not cutoff.is_finite() or not 0 <= cutoff <= 100):
            raise serializers.ValidationError({'qualifying_score': 'Enter a qualifying score between 0 and 100%.'})
        if self.instance and set(self.initial_data).issubset({'qualifying_score', 'score_carryover', 'revision_areas'}):
            # Future-hearing policy edits must not regenerate legacy deliverables
            # or change any requirements attached to a locked historical stage.
            return attrs
        config = attrs.get('concept_config', getattr(self.instance, 'concept_config', {}))
        try:
            config = validate_concept_config(config)
            if 'concept_config' in attrs:
                attrs['concept_config'] = config
        except DjangoValidationError as exc:
            raise serializers.ValidationError({'concept_config': exc.messages}) from exc
        items = attrs.get('deliverables')
        if items is None:
            items = list(self.instance.deliverables.values()) if self.instance else []
        weekly = attrs.get('weekly_reporting', getattr(self.instance, 'weekly_reporting', {}))
        if weekly.get('enabled') and (any(d.get('deliverable_id') == WEEKLY_ID for d in items)
                or attrs.get('minutes_deliverable_id', getattr(self.instance, 'minutes_deliverable_id', 'MINUTES')) == WEEKLY_ID
                and attrs.get('minutes_required', getattr(self.instance, 'minutes_required', False))):
            raise serializers.ValidationError({'weekly_reporting': 'WPR is reserved for the weekly report collection. '
                'Resolve the existing requirement identifier before enabling it.'})
        shared = attrs.get('shared_deliverables', getattr(self.instance, 'shared_deliverables', None))
        generated = with_concept_papers(items, config, shared_items=shared if isinstance(shared, list) else [])
        if generated != items:
            items = attrs['deliverables'] = generated
        from defense.shared_deliverables import validate_shared_deliverables
        if 'shared_deliverables' in attrs or (shared and any(row.get('team_deliverable_id') for row in shared)):
            try:
                attrs['shared_deliverables'] = validate_shared_deliverables(shared, config, items)
            except DjangoValidationError as exc:
                raise serializers.ValidationError({'shared_deliverables': exc.messages}) from exc
        concept_items = [d for d in items if (d.get('file_policy') or {}).get('mode') == 'concepts']
        if any(d.get('deliverable_type', 'pre') != 'pre' for d in concept_items):
            raise serializers.ValidationError('Concept-set documents belong to pre-defense requirements.')
        if config.get('enabled'):
            shared_concepts = [d for d in attrs.get('shared_deliverables') or []
                               if d.get('deliverable_type') == 'pre' and (d.get('file_policy') or {}).get('mode') == 'concepts']
            if not any(d.get('required', True) and d.get('requirement_timing', 'scheduling') == 'scheduling' for d in concept_items + shared_concepts):
                raise serializers.ValidationError('Add a required concept-documents deliverable before enabling concept selection.')
        required = attrs.get('minutes_required', getattr(self.instance, 'minutes_required', False))
        number = attrs.get('minutes_deliverable_id', getattr(self.instance, 'minutes_deliverable_id', 'MINUTES')).strip()
        if not number:
            raise serializers.ValidationError({'minutes_deliverable_id': 'Enter the signed-minutes deliverable number.'})
        if required:
            items = attrs.get('deliverables')
            numbers = [str(d.get('deliverable_id', '')).strip() for d in items] if items is not None else (
                list(self.instance.deliverables.values_list('deliverable_id', flat=True)) if self.instance else []
            )
            if number in numbers:
                raise serializers.ValidationError({'minutes_deliverable_id': 'Use a different number from student-upload deliverables.'})
        if 'minutes_deliverable_id' in attrs:
            attrs['minutes_deliverable_id'] = number
        if self.instance:
            locked, reason = check_stage_locked(self.instance)
            if locked:
                raise serializers.ValidationError(reason)
            if any(key in attrs and attrs[key] != getattr(self.instance, key) for key in ('label', 'code')):
                if stage_identity_locked(self.instance):
                    raise serializers.ValidationError('The stage name and code are retained because submissions or linked history exist.')
            structure_locked, reason = check_stage_structure_locked(self.instance)
            if structure_locked and any(getattr(self.instance, key) != value for key, value in attrs.items()
                    if key not in ('deliverables', 'shared_deliverables', 'qualifying_score', 'score_carryover', 'revision_areas', 'weekly_reporting')):
                raise serializers.ValidationError(reason)
            if structure_locked and 'weekly_reporting' in attrs:
                from defense.weekly_reporting import policy_payload
                old = policy_payload(self.instance)
                if any(old.get(key) != value for key, value in attrs['weekly_reporting'].items()):
                    raise serializers.ValidationError(reason)
            if 'shared_deliverables' in attrs:
                try:
                    validate_shared_changes(self.instance, attrs['shared_deliverables'])
                except DjangoValidationError as exc:
                    raise serializers.ValidationError({'shared_deliverables': exc.messages}) from exc
        return attrs

    @transaction.atomic
    def update(self, instance, validated_data):
        semester = self.context.get('semester')
        locked, reason = check_stage_locked(instance, semester)
        if locked:
            raise serializers.ValidationError(
                {'non_field_errors': [reason or 'This defense stage is locked and cannot be edited.']}
            )

        deliverables_data = validated_data.pop('deliverables', None)
        weekly = validated_data.pop('weekly_reporting', None)
        if weekly is not None:
            from defense.weekly_reporting import save_configuration
            validated_data['weekly_reporting'] = save_configuration(instance, weekly)
        # Validate every edit/removal before any writes, including bulk saves.
        if deliverables_data is not None:
            existing_rows = list(instance.deliverables.all())
            existing = {d.deliverable_id: d for d in existing_rows}
            existing_by_pk = {d.pk: d for d in existing_rows}
            keep, paired, numbers = set(), [], set()
            for item in deliverables_data:
                pk = item.get('id')
                target = existing_by_pk.get(pk) if pk is not None else existing.get(item.get('deliverable_id'))
                if pk is not None and target is None:
                    raise serializers.ValidationError('Unknown deliverable for this stage. Refresh the stage setup.')
                number = item.get('deliverable_id')
                if not number or number in numbers or (target and target.pk in keep):
                    raise serializers.ValidationError('Deliverable numbers must be present and unique.')
                numbers.add(number)
                clean = {k: v for k, v in item.items() if k in REQUIREMENT_FIELDS or k == 'display_order'}
                if target:
                    keep.add(target.pk)
                    if requirement_has_data(instance, target.deliverable_id, policy=target.file_policy) and any(
                            getattr(target, key) != value for key, value in clean.items() if key in REQUIREMENT_FIELDS):
                        raise serializers.ValidationError(f'"{target.label}": {DATA_REASON}')
                paired.append((target, clean))
            for target in existing_rows:
                if target.pk not in keep and requirement_has_data(instance, target.deliverable_id, policy=target.file_policy):
                    raise serializers.ValidationError(f'"{target.label}": {DATA_REASON}')
        if 'shared_deliverables' in validated_data:
            sync_shared_requirements(instance, validated_data['shared_deliverables'] or [])
        stage = super().update(instance, validated_data)
        if 'concept_config' in validated_data:
            self._sync_concept_grading(stage)
        if deliverables_data is not None:
            instance.deliverables.exclude(pk__in=keep).delete()
            for target, item in paired:
                if target:
                    for name, value in item.items():
                        setattr(target, name, value)
                    target.save()
                else:
                    self._create_deliverables(stage, [item])
        
        return stage

    def _create_deliverables(self, stage, deliverables_data):
        """Create deliverables for a stage"""
        import re
        for deliverable_data in deliverables_data:
            dtype = deliverable_data.get('deliverable_type', StageDeliverable.TYPE_PRE)
            required = deliverable_data.get('required')
            if required is None:
                required = dtype == StageDeliverable.TYPE_PRE
            tpl = (deliverable_data.get('archive_file_template') or '').strip()
            if dtype == StageDeliverable.TYPE_POST and not tpl:
                tpl = '{project}'
            if tpl:
                vars_found = re.findall(r'\{[a-zA-Z0-9_]+\}', tpl)
                if len(vars_found) > 3:
                    label = deliverable_data.get('label') or 'Deliverable'
                    raise serializers.ValidationError({
                        'deliverables': f'Template for "{label}" exceeds 3 variables ({len(vars_found)} found). Mobile phone file names have character limits.'
                    })
            StageDeliverable.objects.create(
                defense_stage=stage,
                deliverable_id=deliverable_data.get('deliverable_id', ''),
                label=deliverable_data.get('label', ''),
                deliverable_type=dtype,
                required=bool(required),
                requirement_timing=deliverable_data.get('requirement_timing', 'scheduling'),
                deadline_hours_before=deliverable_data.get('deadline_hours_before', 24),
                display_order=deliverable_data.get('display_order', 1),
                archive_note=deliverable_data.get('archive_note', ''),
                archive_file_template=tpl,
                is_restricted=bool(deliverable_data.get('is_restricted', False)),
                is_defense_material=bool(deliverable_data.get('is_defense_material', False)),
                verdict_condition=deliverable_data.get('verdict_condition', StageDeliverable.VERDICT_CONDITION_ALL_PASS),
                file_format=deliverable_data.get('file_format', StageDeliverable.FORMAT_ANY),
                file_policy=deliverable_data.get('file_policy', {}),
            )


class StageGradingConfigSerializer(serializers.ModelSerializer):
    weights = serializers.SerializerMethodField()
    semester_id = serializers.IntegerField(source='semester.id', read_only=True)
    panel_rubric_id = serializers.IntegerField(source='panel_rubric.id', read_only=True, allow_null=True)
    panel_rubric_name = serializers.CharField(source='panel_rubric.name', read_only=True, allow_null=True)
    adviser_rubric_id = serializers.IntegerField(source='adviser_rubric.id', read_only=True, allow_null=True)
    adviser_rubric_name = serializers.CharField(source='adviser_rubric.name', read_only=True, allow_null=True)
    peer_rubric_id = serializers.IntegerField(source='peer_rubric.id', read_only=True, allow_null=True)
    peer_rubric_name = serializers.CharField(source='peer_rubric.name', read_only=True, allow_null=True)
    is_locked = serializers.SerializerMethodField()
    lock_reason = serializers.SerializerMethodField()

    class Meta:
        model = StageGradingConfig
        fields = [
            'id',
            'semester_id',
            'default_slot_duration_minutes',
            'panel_weight',
            'adviser_weight',
            'peer_weight',
            'panel_rubric_id',
            'panel_rubric_name',
            'adviser_rubric_id',
            'adviser_rubric_name',
            'peer_rubric_id',
            'peer_rubric_name',
            'weights',
            'is_locked',
            'lock_reason',
            'updated_at',
        ]
        read_only_fields = ['id', 'semester_id', 'is_locked', 'lock_reason', 'updated_at']

    def get_weights(self, obj):
        return {
            'panel': obj.panel_weight,
            'adviser': obj.adviser_weight,
            'peer': obj.peer_weight,
        }

    def get_is_locked(self, obj):
        locked, _ = check_stage_structure_locked(obj.defense_stage, obj.semester)
        return locked

    def get_lock_reason(self, obj):
        _, reason = check_stage_structure_locked(obj.defense_stage, obj.semester)
        return reason


class StageGradingConfigWriteSerializer(serializers.Serializer):
    default_slot_duration_minutes = serializers.IntegerField(min_value=15, max_value=240, required=False, allow_null=True)
    panel_weight = serializers.IntegerField(min_value=0, max_value=100, required=False)
    adviser_weight = serializers.IntegerField(min_value=0, max_value=100, required=False)
    peer_weight = serializers.IntegerField(min_value=0, max_value=100, required=False)
    panel_rubric_id = serializers.IntegerField(required=False, allow_null=True)
    adviser_rubric_id = serializers.IntegerField(required=False, allow_null=True)
    peer_rubric_id = serializers.IntegerField(required=False, allow_null=True)

    def _resolve_rubric(self, rubric_id, evaluation_type):
        if rubric_id is None:
            return None
        from grading.rubrics.models import Rubric
        from django.db.models import Q

        eval_map = {
            'panel': Rubric.EVAL_PANEL,
            'adviser': Rubric.EVAL_ADVISER,
            'peer': Rubric.EVAL_PEER,
        }
        expected_eval = eval_map[evaluation_type]
        field_key = f'{evaluation_type}_rubric_id'
        config = self.context['config']
        try:
            rubric = Rubric.objects.get(pk=rubric_id)
        except Rubric.DoesNotExist as exc:
            raise serializers.ValidationError({field_key: 'Rubric does not exist.'}) from exc
        if rubric.status != Rubric.STATUS_PUBLISHED:
            raise serializers.ValidationError({field_key: 'Only published rubrics can be assigned.'})
        if rubric.scope != Rubric.SCOPE_CAPSTONE:
            raise serializers.ValidationError({field_key: 'Rubric scope must be Capstone.'})
        if rubric.evaluation_type != expected_eval:
            raise serializers.ValidationError(
                {field_key: f'Rubric must use {evaluation_type} evaluation type.'}
            )

        # Check if rubric is already assigned to a different stage in the same semester
        other_config = StageGradingConfig.objects.filter(
            semester=config.semester
        ).exclude(
            defense_stage=config.defense_stage
        ).filter(
            Q(panel_rubric=rubric) | Q(adviser_rubric=rubric) | Q(peer_rubric=rubric)
        ).select_related('defense_stage').first()

        if other_config:
            raise serializers.ValidationError(
                {field_key: f"This rubric is already assigned to stage '{other_config.defense_stage.label}'."}
            )

        if rubric.defense_stage_id != config.defense_stage_id:
            rubric.defense_stage = config.defense_stage
            rubric.save(update_fields=['defense_stage'])
        return rubric

    def validate(self, attrs):
        config = self.context['config']
        from grading.grades.evaluation_policy import concept_stage, PANEL_ONLY_WEIGHTS
        if concept_stage(config.defense_stage):
            if any(field in attrs and attrs[field] != value for field, value in PANEL_ONLY_WEIGHTS.items()):
                raise serializers.ValidationError({'weights': 'Concept selection uses Panel 100%, Adviser 0%, Peer 0%.'})
            for role in ('adviser', 'peer'):
                if attrs.get(f'{role}_rubric_id') is not None:
                    raise serializers.ValidationError({f'{role}_rubric_id': 'This evaluation is not required for concept selection.'})
            attrs.update(PANEL_ONLY_WEIGHTS)
        panel_weight = attrs.get('panel_weight', config.panel_weight)
        adviser_weight = attrs.get('adviser_weight', config.adviser_weight)
        peer_weight = attrs.get('peer_weight', config.peer_weight)
        total = panel_weight + adviser_weight + peer_weight
        if total != 100:
            raise serializers.ValidationError(
                {'weights': 'Panel, adviser, and peer weights must total 100%.'},
            )

        # Check lock status if weights or rubrics are being changed
        changing_panel_w = 'panel_weight' in attrs and attrs['panel_weight'] != config.panel_weight
        changing_adviser_w = 'adviser_weight' in attrs and attrs['adviser_weight'] != config.adviser_weight
        changing_peer_w = 'peer_weight' in attrs and attrs['peer_weight'] != config.peer_weight
        changing_panel_r = 'panel_rubric_id' in attrs and attrs['panel_rubric_id'] != (config.panel_rubric_id)
        changing_adviser_r = 'adviser_rubric_id' in attrs and attrs['adviser_rubric_id'] != (config.adviser_rubric_id)
        changing_peer_r = 'peer_rubric_id' in attrs and attrs['peer_rubric_id'] != (config.peer_rubric_id)

        if changing_panel_w or changing_adviser_w or changing_peer_w or changing_panel_r or changing_adviser_r or changing_peer_r:
            locked, reason = check_stage_structure_locked(config.defense_stage, config.semester)
            if locked:
                raise serializers.ValidationError(
                    {'rubric': reason or 'Stage configuration cannot be changed because defenses are already scheduled or officially completed.'}
                )

        attrs['panel_weight'] = panel_weight
        attrs['adviser_weight'] = adviser_weight
        attrs['peer_weight'] = peer_weight
        if 'panel_rubric_id' in attrs:
            attrs['panel_rubric'] = self._resolve_rubric(attrs.pop('panel_rubric_id'), 'panel')
        if 'adviser_rubric_id' in attrs:
            attrs['adviser_rubric'] = self._resolve_rubric(attrs.pop('adviser_rubric_id'), 'adviser')
        if 'peer_rubric_id' in attrs:
            attrs['peer_rubric'] = self._resolve_rubric(attrs.pop('peer_rubric_id'), 'peer')
        return attrs

    def save(self):
        config = self.context['config']
        old_rubrics = [config.panel_rubric, config.adviser_rubric, config.peer_rubric]
        update_fields = []
        for field in ['panel_weight', 'adviser_weight', 'peer_weight', 'default_slot_duration_minutes']:
            if field in self.validated_data:
                setattr(config, field, self.validated_data[field])
                update_fields.append(field)
        for field in ['panel_rubric', 'adviser_rubric', 'peer_rubric']:
            if field in self.validated_data:
                setattr(config, field, self.validated_data[field])
                update_fields.append(field)
        if update_fields:
            config.save(update_fields=update_fields + ['updated_at'])

        # Clear defense_stage linkage for old rubrics that were unassigned
        for old_r in old_rubrics:
            if old_r and old_r not in [config.panel_rubric, config.adviser_rubric, config.peer_rubric]:
                # Check if unassigned from all fields
                still_used = StageGradingConfig.objects.filter(
                    semester=config.semester
                ).filter(
                    Q(panel_rubric=old_r) | Q(adviser_rubric=old_r) | Q(peer_rubric=old_r)
                ).exists()
                if not still_used:
                    old_r.defense_stage = None
                    old_r.save(update_fields=['defense_stage'])

        self._sync_rubrics(config)
        return config

    def _sync_rubrics(self, config):
        from grading.rubrics.models import Rubric

        Rubric.objects.filter(
            scope=Rubric.SCOPE_CAPSTONE,
            defense_stage=config.defense_stage,
            semester=config.semester,
        ).update(
            panel_weight=config.panel_weight,
            adviser_weight=config.adviser_weight,
            peer_weight=config.peer_weight,
        )
