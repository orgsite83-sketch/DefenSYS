"""Shared validation for signature uploads through settings and self-profile."""

from pathlib import Path

from django.core.exceptions import ValidationError as DjangoValidationError
from rest_framework import serializers


MAX_SIGNATURE_BYTES = 2 * 1024 * 1024


class SignatureImageField(serializers.ImageField):
    def to_internal_value(self, data):
        if getattr(data, 'size', 0) > MAX_SIGNATURE_BYTES:
            raise serializers.ValidationError('Signature image must be 2 MB or smaller.')
        extension = Path(getattr(data, 'name', '')).suffix.lower()
        if extension not in ('.png', '.jpg', '.jpeg'):
            raise serializers.ValidationError('Upload a PNG or JPG signature image.')
        try:
            image = super().to_internal_value(data)
        except DjangoValidationError as exc:
            raise serializers.ValidationError(exc.messages) from exc
        if image.image.format not in ('PNG', 'JPEG'):
            raise serializers.ValidationError('Upload a PNG or JPG signature image.')
        return image
