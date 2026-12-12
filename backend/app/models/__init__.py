"""
SQLAlchemy модели
"""

from app.core.database import Base
from app.models.audit import AuditLog
from app.models.question import ImageAsset, Question, QuestionType
from app.models.submission import Answer, Submission, SubmissionStatus
from app.models.system_config import SystemConfig
from app.models.teacher_application import ApplicationStatus, TeacherApplication
from app.models.test import Test, TestQuestion, TestStatus, TestVariant
from app.models.topic import Topic
from app.models.user import Role, User

__all__ = [
    "Base",
    "User",
    "Role",
    "Topic",
    "Question",
    "QuestionType",
    "ImageAsset",
    "Test",
    "TestStatus",
    "TestQuestion",
    "TestVariant",
    "Submission",
    "SubmissionStatus",
    "Answer",
    "AuditLog",
    "SystemConfig",
    "TeacherApplication",
    "ApplicationStatus",
]
