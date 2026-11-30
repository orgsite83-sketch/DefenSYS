"""
Forgot-password OTP flow:
  1. POST /api/password-reset/            → generates 6-digit OTP & sends via email
  2. POST /api/password-reset/verify-otp/ → verifies 6-digit OTP & issues reset token
  3. POST /api/password-reset/confirm/    → validates reset token & updates password
"""

import logging
import secrets
from datetime import timedelta

from django.conf import settings
from django.contrib.auth import get_user_model
from django.contrib.auth.hashers import check_password, make_password
from django.contrib.auth.password_validation import validate_password
from django.contrib.auth.tokens import default_token_generator
from django.core.exceptions import ValidationError
from django.db import transaction
from django.db.models import Q
from django.utils import timezone
from django.utils.encoding import force_bytes, force_str
from django.utils.http import urlsafe_base64_decode, urlsafe_base64_encode
from rest_framework import status
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView

from defensys_backend.throttling import SharedAnonRateThrottle

from authentication_access_control.models import PasswordResetOTP
from authentication_access_control.token_revocation import revoke_refresh_tokens
from notifications.email_service import (
    send_password_changed_email,
    send_password_reset_otp_email,
)
from notifications.sms_service import (
    clean_phone_number,
    mask_phone_number,
    send_password_reset_otp_sms,
)

logger = logging.getLogger(__name__)
User = get_user_model()


def _mask_email(email: str) -> str:
    """Mask email for safe client-side display (e.g., j***e@example.com)."""
    if not email or '@' not in email:
        return ''
    parts = email.split('@', 1)
    name, domain = parts[0], parts[1]
    if len(name) <= 2:
        masked_name = name[0] + '*'
    else:
        masked_name = name[0] + ('*' * min(len(name) - 2, 6)) + name[-1]
    return f'{masked_name}@{domain}'


OTP_MAX_ATTEMPTS = 5
INVALID_CODE_MESSAGE = 'Invalid or expired verification code.'
INVALID_SESSION_MESSAGE = 'This password reset session is invalid or has expired. Please start over.'


def _request_limit_reached(user):
    """True when this account was already sent its hourly quota of reset codes."""
    limit = int(getattr(settings, 'PASSWORD_RESET_MAX_REQUESTS_PER_HOUR', 5))
    since = timezone.now() - timedelta(hours=1)
    return PasswordResetOTP.objects.filter(user=user, created_at__gte=since).count() >= limit


def _burn_hash_time(code):
    """Spend the same time as a real code check so unknown accounts are not distinguishable."""
    check_password(code, make_password('0' * 6))


# ── Throttles ────────────────────────────────────────────────────────

class PasswordResetThrottle(SharedAnonRateThrottle):
    scope = 'password_reset'


class PasswordResetVerifyThrottle(SharedAnonRateThrottle):
    scope = 'password_reset_verify'


class PasswordResetConfirmThrottle(SharedAnonRateThrottle):
    scope = 'password_reset_confirm'



# ── Step 1: Request 6-digit OTP ──────────────────────────────────────

class RequestPasswordResetView(APIView):
    """
    POST /api/password-reset/
    Body: { "identifier": "<username, email, or phone>", "delivery_method": "email" | "sms" }

    Generates a 6-digit verification code and dispatches it via email or SMS.
    Always returns 200 on non-existent accounts to prevent user enumeration.
    """
    permission_classes = [AllowAny]
    throttle_classes = [PasswordResetThrottle]

    def post(self, request):
        identifier = (request.data.get('identifier') or '').strip()
        delivery_method = (request.data.get('delivery_method') or 'email').strip().lower()
        if delivery_method not in ('email', 'sms'):
            delivery_method = 'email'

        if not identifier:
            return Response(
                {'detail': 'Please provide your student/employee ID, email address, or phone number.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        # Look up by username, email, or phone number
        user_q = Q(username=identifier) | Q(email__iexact=identifier)
        cleaned_phone = clean_phone_number(identifier)
        if cleaned_phone:
            user_q |= Q(phone_number=cleaned_phone)

        user = User.objects.filter(user_q, is_active=True).first()

        expiry_seconds = getattr(settings, 'PASSWORD_RESET_OTP_TIMEOUT', 600)
        expires_at = timezone.now() + timedelta(seconds=expiry_seconds)

        if delivery_method == 'sms':
            if user:
                if not getattr(user, 'phone_number', '').strip() or _request_limit_reached(user):
                    # Same response as an unknown account, so the SMS step cannot reveal
                    # which accounts exist or which have a phone number on file.
                    logger.info('password_reset (sms): no code sent for user_id=%s', user.pk)
                    return Response({
                        'detail': 'A 6-digit verification code has been sent to your mobile phone.',
                        'delivery_method': 'sms',
                        'masked_target': '',
                        'masked_phone': '',
                    })

                # Invalidate previous unverified/unused OTPs for this user
                PasswordResetOTP.objects.filter(
                    user=user,
                    is_used=False,
                ).update(is_used=True)

                otp_code = f'{secrets.randbelow(1000000):06d}'
                hashed_otp = make_password(otp_code)
                PasswordResetOTP.objects.create(
                    user=user,
                    otp_code_hash=hashed_otp,
                    expires_at=expires_at,
                )

                sms_sent = send_password_reset_otp_sms(user, otp_code)
                if not sms_sent:
                    logger.error(
                        'password_reset: Failed to send OTP SMS to user_id=%s phone=%s',
                        user.pk,
                        user.phone_number,
                    )
                    return Response(
                        {
                            'detail': (
                                'Failed to send verification SMS due to a carrier delivery error. '
                                'Please try again later or choose Email verification.'
                            )
                        },
                        status=status.HTTP_500_INTERNAL_SERVER_ERROR,
                    )
                logger.info('password_reset: 6-digit OTP sent via SMS to user_id=%s', user.pk)
                masked_phone = mask_phone_number(user.phone_number)
                return Response({
                    'detail': 'A 6-digit verification code has been sent to your mobile phone.',
                    'delivery_method': 'sms',
                    'masked_target': masked_phone,
                    'masked_phone': masked_phone,
                })
            else:
                logger.info('password_reset (sms): no action for identifier=%r', identifier)
                return Response({
                    'detail': 'A 6-digit verification code has been sent to your mobile phone.',
                    'delivery_method': 'sms',
                    'masked_target': '',
                    'masked_phone': '',
                })

        # Default Email flow
        if user and user.email and not _request_limit_reached(user):
            masked_email = _mask_email(user.email)
            PasswordResetOTP.objects.filter(
                user=user,
                is_used=False,
            ).update(is_used=True)

            otp_code = f'{secrets.randbelow(1000000):06d}'
            hashed_otp = make_password(otp_code)
            PasswordResetOTP.objects.create(
                user=user,
                otp_code_hash=hashed_otp,
                expires_at=expires_at,
            )

            email_sent = send_password_reset_otp_email(user, otp_code)
            if not email_sent:
                logger.error(
                    'password_reset: Failed to send OTP email to user_id=%s email=%s',
                    user.pk,
                    user.email,
                )
                return Response(
                    {
                        'detail': (
                            'Failed to send password reset email due to a mail delivery error. '
                            'Please try again later or contact support.'
                        )
                    },
                    status=status.HTTP_500_INTERNAL_SERVER_ERROR,
                )
            logger.info('password_reset: 6-digit OTP sent to user_id=%s via email', user.pk)
            return Response({
                'detail': 'A 6-digit verification code has been sent to your email address.',
                'delivery_method': 'email',
                'masked_target': masked_email,
                'masked_email': masked_email,
            })
        else:
            logger.info('password_reset (email): no action for identifier=%r', identifier)
            return Response({
                'detail': 'A 6-digit verification code has been sent to your email address.',
                'delivery_method': 'email',
                'masked_target': '',
                'masked_email': '',
            })


# ── Step 2: Verify 6-digit OTP ────────────────────────────────────────

class VerifyPasswordResetOTPView(APIView):
    """
    POST /api/password-reset/verify-otp/
    Body: { "identifier": "<username, email, or phone>", "otp_code": "123456" }

    Validates the 6-digit OTP code. If valid, generates and returns a single-use reset_token.
    """
    permission_classes = [AllowAny]
    throttle_classes = [PasswordResetVerifyThrottle]

    def post(self, request):
        identifier = (request.data.get('identifier') or '').strip()
        otp_code = (request.data.get('otp_code') or '').strip()

        if not identifier or not otp_code:
            return Response(
                {'detail': 'Please provide your ID/email/phone and 6-digit verification code.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if len(otp_code) != 6 or not otp_code.isdigit():
            return Response(
                {'detail': 'The verification code must be exactly 6 digits.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        user_q = Q(username=identifier) | Q(email__iexact=identifier)
        cleaned_phone = clean_phone_number(identifier)
        if cleaned_phone:
            user_q |= Q(phone_number=cleaned_phone)

        user = User.objects.filter(user_q, is_active=True).first()
        invalid = Response({'detail': INVALID_CODE_MESSAGE}, status=status.HTTP_400_BAD_REQUEST)

        if not user:
            _burn_hash_time(otp_code)
            return invalid

        # Lock the code row so concurrent guesses cannot all read the same attempt count.
        with transaction.atomic():
            otp_record = PasswordResetOTP.objects.select_for_update().filter(
                user=user,
                is_used=False,
                is_verified=False,
            ).first()

            # Every failure answers identically, so the response never reveals whether the
            # account exists, has an active code, or how many guesses remain.
            if otp_record is None or otp_record.expires_at < timezone.now():
                _burn_hash_time(otp_code)
                return invalid

            if otp_record.attempts >= OTP_MAX_ATTEMPTS:
                otp_record.is_used = True
                otp_record.save(update_fields=['is_used'])
                return invalid

            if not check_password(otp_code, otp_record.otp_code_hash):
                otp_record.attempts += 1
                if otp_record.attempts >= OTP_MAX_ATTEMPTS:
                    otp_record.is_used = True
                otp_record.save(update_fields=['attempts', 'is_used'])
                return invalid

            # OTP verified! Generate secure reset token
            reset_token = secrets.token_urlsafe(32)
            otp_record.is_verified = True
            otp_record.reset_token = reset_token
            otp_record.save(update_fields=['is_verified', 'reset_token'])

        uidb64 = urlsafe_base64_encode(force_bytes(user.pk))
        return Response({
            'detail': 'Verification code confirmed.',
            'reset_token': reset_token,
            'uidb64': uidb64,
        })


# ── Step 3: Confirm new password ─────────────────────────────────────

class ConfirmPasswordResetAPIView(APIView):
    """
    POST /api/password-reset/confirm/
    Body: { "uidb64": "...", "reset_token": "...", "new_password": "...", "confirm_password": "..." }
    (Also supports legacy 'token' parameter for backwards compatibility)
    """
    permission_classes = [AllowAny]
    throttle_classes = [PasswordResetConfirmThrottle]

    def _get_user(self, uidb64):
        try:
            uid = force_str(urlsafe_base64_decode(uidb64))
            return User.objects.get(pk=uid)
        except (TypeError, ValueError, OverflowError, User.DoesNotExist):
            return None

    def post(self, request):
        uidb64 = request.data.get('uidb64')
        reset_token = request.data.get('reset_token') or request.data.get('token')
        new_password = request.data.get('new_password', '')
        confirm_password = request.data.get('confirm_password', '')

        if not uidb64 or not reset_token:
            return Response(
                {'detail': 'Invalid request parameters.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        user = self._get_user(uidb64)
        if user is None:
            return Response({'detail': INVALID_SESSION_MESSAGE}, status=status.HTTP_400_BAD_REQUEST)

        # Check OTP reset token first
        otp_record = PasswordResetOTP.objects.filter(
            user=user,
            reset_token=reset_token,
            is_verified=True,
            is_used=False,
            expires_at__gte=timezone.now(),
        ).first()

        # Fallback to default Django token generator if OTP record not found
        is_valid = False
        if otp_record:
            is_valid = True
        elif default_token_generator.check_token(user, reset_token):
            is_valid = True

        if not is_valid:
            return Response(
                {'detail': INVALID_SESSION_MESSAGE},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if not new_password:
            return Response(
                {'detail': 'Password is required.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if new_password != confirm_password:
            return Response(
                {'detail': 'New password and confirmation do not match.'},
                status=status.HTTP_400_BAD_REQUEST,
            )

        try:
            validate_password(new_password, user=user)
        except ValidationError as exc:
            return Response(
                {'detail': exc.messages[0]},
                status=status.HTTP_400_BAD_REQUEST,
            )

        with transaction.atomic():
            if otp_record:
                # Consume the single-use token under a row lock so two concurrent
                # confirmations cannot both succeed with it.
                locked = PasswordResetOTP.objects.select_for_update().filter(pk=otp_record.pk, is_used=False).first()
                if locked is None:
                    return Response({'detail': INVALID_SESSION_MESSAGE}, status=status.HTTP_400_BAD_REQUEST)
                locked.is_used = True
                locked.save(update_fields=['is_used'])
            user.set_password(new_password)
            user.save(update_fields=['password'])
            # A reset must end every existing session, including a thief's refresh token.
            revoke_refresh_tokens(user)

        # Send confirmation email (best-effort).
        try:
            email_sent = send_password_changed_email(user)
            if not email_sent:
                logger.warning('password_reset: password changed but confirmation email failed for user_id=%s', user.pk)
        except Exception as e:
            logger.warning('password_reset: error sending confirmation email for user_id=%s: %s', user.pk, e)

        # Create in-app system notification.
        try:
            from notifications.services import create_notification
            from notifications.models import NotificationCategory, NotificationPriority
            create_notification(
                recipient=user,
                title='Password Reset Successful',
                message='Your account password was successfully reset. If you did not request this change, please contact system support immediately.',
                category=NotificationCategory.SECURITY,
                priority=NotificationPriority.HIGH,
                action_route='/me/profile',
            )
        except Exception as e:
            logger.warning('password_reset: error creating system notification for user_id=%s: %s', user.pk, e)

        logger.info('password_reset: user_id=%s successfully reset password', user.pk)
        return Response({'detail': 'Your password has been reset successfully.'})


