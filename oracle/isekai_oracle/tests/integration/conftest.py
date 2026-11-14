"""Shared fixtures for integration tests.

The fixtures defined in ``support/`` are registered here: pytest collects a
conftest's fixtures from its namespace, so each one is imported and listed in
``__all__``. Helpers that are not fixtures are imported from their ``support``
module by the suites that use them.
"""

from collections.abc import Callable, Iterator
from uuid import uuid4

import pytest

from isekai_oracle.floors.service import register_generation_job_scheduler
from isekai_oracle.invention import offer_progress
from isekai_oracle.services import link_service
from isekai_oracle.tests.integration.support.captures import capture_dir
from isekai_oracle.tests.integration.support.floors import legacy_floor_record
from isekai_oracle.tests.integration.support.invention import (
    configured_engine,
    generation_jobs_scheduled,
    no_backoff,
    parked_invention_jobs,
    rite_granter,
    serve_persona,
    stolen_claim,
    tracked_progress,
)
from isekai_oracle.tests.integration.support.link_frames import link_logs
from isekai_oracle.tests.integration.support.link_socket import link_app, open_link
from isekai_oracle.tests.integration.support.offers import impatient, no_model
from isekai_oracle.tests.integration.support.personas import personas_on_every_floor, real_persona_allotment
from isekai_oracle.tests.integration.support.runs import run_logs
from isekai_oracle.tests.integration.support.skills import grant_skill, mined_motif_row
from isekai_oracle.tests.integration.support.statements import (
    count_actor_event_window_locks,
    count_floor_record_updates,
    count_for_update_statements,
    count_placed_attribute_locks,
)
from isekai_oracle.tests.integration.support.tenancy import org_a_with_user_a, org_b_with_membership

__all__ = [
    "capture_dir",
    "configured_engine",
    "count_actor_event_window_locks",
    "count_floor_record_updates",
    "count_for_update_statements",
    "count_placed_attribute_locks",
    "generation_jobs_scheduled",
    "grant_skill",
    "impatient",
    "legacy_floor_record",
    "link_app",
    "link_logs",
    "mined_motif_row",
    "no_backoff",
    "no_model",
    "open_link",
    "org_a_with_user_a",
    "org_b_with_membership",
    "parked_invention_jobs",
    "personas_on_every_floor",
    "real_persona_allotment",
    "rite_granter",
    "run_logs",
    "serve_persona",
    "stolen_claim",
    "tracked_progress",
]


@pytest.fixture(autouse=True)
def instant_model_backoff(request: pytest.FixtureRequest) -> None:
    """No integration test waits out the model-call retry backoff for real.

    A test that schedules a job without serving a model reaches the default
    client, which cannot connect; ``invention_service`` then sleeps its
    ``BACKOFF_SECONDS`` (1 s + 4 s) between the three attempts. Nine link tests
    paid that five seconds each just to let a detached job end. A test that
    asserts on the sleeps patches ``SLEEP`` itself, after this fixture.
    """
    request.getfixturevalue("no_backoff")


@pytest.fixture
def actor_factory() -> Callable[[], str]:
    """A factory for fresh contract-side actor ids, so rows never collide across the suite.

    Returns a callable rather than a single id: a test that needs two distinct
    actors calls it twice, which a plain value fixture cannot express.
    """

    def _make() -> str:
        return f"player:{uuid4()}"

    return _make


@pytest.fixture
def actor(actor_factory: Callable[[], str]) -> str:
    """A fresh contract-side actor id for a test that needs exactly one."""
    return actor_factory()


@pytest.fixture(autouse=True)
def no_generation_job_scheduler() -> Iterator[None]:
    """No generation-job scheduler is registered unless a test asks for one (the post-commit seam, RFC 0010 S3, A4).

    ``register_generation_job_scheduler`` is process-global: a scheduler a test
    registered, or one a unit test's ``main.lifespan`` left behind, would
    otherwise start jobs in a later test on the same worker, and a test that
    expects its rows to stay ``queued`` would flake.
    """
    register_generation_job_scheduler(None)
    yield
    register_generation_job_scheduler(None)


@pytest.fixture(autouse=True)
def quiet_refresh_state() -> Iterator[None]:
    """``link_service.mark_refresh_due`` writes process-lifetime state; every integration test needs a clean one.

    This is the one reset of that state, before and after each test; a module
    must not redefine it (``test_link_state_isolation.py`` fails on a fixture that does).

    The offer-progress tracker's latency window is process-lifetime too, and
    every suite that runs a real offer candidate feeds it, so it is emptied
    here as well (#687); ``tracked_progress`` swaps in a private one instead.
    """
    link_service.reset()
    offer_progress.progress.reset()
    yield
    link_service.reset()
    offer_progress.progress.reset()
