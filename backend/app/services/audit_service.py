import logging
from datetime import datetime
from typing import Any, Dict, Optional
from uuid import UUID

from fastapi import Request
from sqlalchemy.ext.asyncio import AsyncSession

from app.models.audit import AuditLog

logger = logging.getLogger(__name__)


class AuditService:
    SENSITIVE_KEYS = {
        "password",
        "password_hash",
        "token",
        "access_token",
        "refresh_token",
        "secret",
        "api_key",
        "credentials",
        "old_password",
        "new_password",
    }

    @classmethod
    def _mask_sensitive_data(cls, data: Any) -> Any:
        """
        Рекурсивно ищет чувствительные ключи в словарях и маскирует их.
        """
        if isinstance(data, dict):
            return {
                k: (
                    "***MASKED***"
                    if k.lower() in cls.SENSITIVE_KEYS
                    else cls._mask_sensitive_data(v)
                )
                for k, v in data.items()
            }
        elif isinstance(data, list):
            return [cls._mask_sensitive_data(item) for item in data]
        return data

    @classmethod
    async def log_event(
        cls,
        db: AsyncSession,
        action: str,
        user_id: Optional[UUID] = None,
        resource_type: Optional[str] = None,
        resource_id: Optional[UUID] = None,
        details: Optional[Dict[str, Any]] = None,
        ip_address: Optional[str] = None,
        user_agent: Optional[str] = None,
    ) -> AuditLog:
        """
        Универсальный метод для логирования событий.
        """
        # Маскируем чувствительные данные перед сохранением
        masked_details = cls._mask_sensitive_data(details) if details else None

        audit_entry = AuditLog(
            user_id=user_id,
            action=action,
            resource_type=resource_type,
            resource_id=resource_id,
            details=masked_details,
            ip_address=ip_address,
            user_agent=user_agent,
            timestamp=datetime.utcnow(),
        )
        db.add(audit_entry)
        return audit_entry

    @classmethod
    async def log_request(
        cls,
        action: str,
        request: Request,
        db: AsyncSession,
        user_id: Optional[UUID] = None,
        resource_type: Optional[str] = None,
        resource_id: Optional[UUID] = None,
        details: Optional[Dict[str, Any]] = None,
    ) -> AuditLog:
        """
        Логирование события с автоматическим извлечением IP и User-Agent из запроса FastAPI.
        """
        ip_address = request.client.host if request.client else None
        user_agent = request.headers.get("user-agent")

        return await cls.log_event(
            db=db,
            action=action,
            user_id=user_id,
            resource_type=resource_type,
            resource_id=resource_id,
            details=details,
            ip_address=ip_address,
            user_agent=user_agent,
        )


audit_service = AuditService()
