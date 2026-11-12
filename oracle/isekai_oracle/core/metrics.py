"""Prometheus ASGI app for /metrics with custom business metrics.

OpenTelemetry Auto-Instrumentation:
    When using OpenTelemetry auto-instrumentation (recommended), the following
    HTTP metrics are automatically collected WITHOUT any code changes:

    - http.server.request.duration - Request latency histogram
    - http.server.active_requests - Active requests gauge
    - http.server.request.size - Request body size histogram
    - http.server.response.size - Response body size histogram

    Metrics include labels: http.method, http.route, http.status_code, etc.

    To enable OpenTelemetry auto-instrumentation:
        pip install opentelemetry-distro opentelemetry-exporter-prometheus
        opentelemetry-instrument python -m uvicorn app.main:app

Business Domain Metrics:
    This module defines CUSTOM metrics for application-specific operations that
    are not covered by auto-instrumentation. These track business logic events,
    domain operations, and application-specific performance indicators.

Usage Guidelines:
    - Record metrics AFTER successful operations (post-commit, post-response)
    - Use consistent label names across metrics (environment, query_type, etc.)
    - Keep histogram observations lightweight (avoid expensive operations inside timing)
    - Don't add metrics to every operation (performance overhead)
    - Focus on domain-specific operations (create, delete, upload, etc.)

Usage Examples:

    # Counter: Increment after successful operation
    from isekai_oracle.core.metrics import users_created_total
    from isekai_oracle.core.config import settings

    async def create_user(...):
        user = User(...)
        await session.commit()
        # Increment AFTER successful commit
        users_created_total.labels(environment=settings.environment).inc()
        return user

    # Histogram: Observe document upload sizes
    from isekai_oracle.core.metrics import document_upload_size_bytes

    async def upload_document(file: UploadFile):
        file_data = await file.read()
        size_bytes = len(file_data)
        # Record size in histogram (no labels needed)
        document_upload_size_bytes.observe(size_bytes)
        ...

    # Histogram: Track database query duration
    from isekai_oracle.core.metrics import database_query_duration_seconds
    import time

    start = time.perf_counter()
    result = await session.execute(query)
    duration = time.perf_counter() - start
    # Observe duration with query_type label
    database_query_duration_seconds.labels(query_type="select").observe(duration)

    # Gauge: Track active resource counts
    from isekai_oracle.core.metrics import active_memberships_gauge

    # Increment when creating membership
    active_memberships_gauge.labels(environment=settings.environment).inc()

    # Decrement when deleting membership
    active_memberships_gauge.labels(environment=settings.environment).dec()

    # Counter with multiple labels
    from isekai_oracle.core.metrics import activity_log_entries_created

    activity_log_entries_created.labels(
        resource_type="organization",
        action="delete"
    ).inc()

Viewing Metrics:
    Metrics are exposed at GET /metrics in Prometheus exposition format.

    Example output:
        # HELP users_created_total Total number of users created
        # TYPE users_created_total counter
        users_created_total{environment="production"} 1234.0
        users_created_total{environment="staging"} 56.0

        # HELP database_query_duration_seconds Database query duration in seconds
        # TYPE database_query_duration_seconds histogram
        database_query_duration_seconds_bucket{query_type="select",le="0.001"} 123
        database_query_duration_seconds_bucket{query_type="select",le="0.01"} 456
        database_query_duration_seconds_sum{query_type="select"} 12.34
        database_query_duration_seconds_count{query_type="select"} 500
"""

from prometheus_client import Counter, Gauge, Histogram, make_asgi_app

# Business domain metrics (HTTP metrics come from OpenTelemetry auto-instrumentor)
users_created_total = Counter(
    "users_created_total",
    "Total number of users created",
    ["environment"],
)

organizations_created_total = Counter(
    "organizations_created_total",
    "Total number of organizations created",
    ["environment"],
)

memberships_created_total = Counter(
    "memberships_created_total",
    "Total number of memberships created",
    ["environment"],
)

active_memberships_gauge = Gauge(
    "active_memberships_gauge",
    "Current number of active memberships",
    ["environment"],
)

document_upload_size_bytes = Histogram(
    "document_upload_size_bytes",
    "Document upload file sizes in bytes",
    buckets=[1e5, 1e6, 10e6, 50e6, 100e6, 500e6],
)

database_query_duration_seconds = Histogram(
    "database_query_duration_seconds",
    "Database query duration in seconds",
    ["query_type"],
    buckets=[0.001, 0.01, 0.05, 0.1, 0.5, 1.0],
)

activity_log_entries_created = Counter(
    "activity_log_entries_created",
    "Total number of activity log entries created",
    ["resource_type", "action"],
)

verb_proficiency_updates_total = Counter(
    "verb_proficiency_updates_total",
    "Total number of verb proficiency updates",
    ["verb", "outcome"],
)

# Credited play only, never decay -- the convention skill_proficiency_updates_total
# states below, for the same reason: this counts pools grown by surviving damage,
# trading will, dodging and spending mana (RFC 0015 A2), so folding D-DEATH's
# subtractions in would make the total unreadable as either one.
vital_credit_updates_total = Counter(
    "vital_credit_updates_total",
    "Total number of vitality/resolve/luck/calm/body/mana credit updates earned by play",
    ["kind"],
)

link_events_total = Counter(
    "link_events_total",
    "Total number of event envelopes ingested over the link",
    ["world"],
)

# Items, not dispatches (#786): one increment per grant per process, at the
# same point as the one link_grant_undeliverable WARNING. `reason` is one of
# link_service's four internal strings (motif_stripped, motif_unresolved,
# refused, unreported). Process-lifetime: never decremented or reset.
link_grants_undeliverable_total = Counter(
    "link_grants_undeliverable_total",
    "Total number of grants marked undeliverable after the per-item hello cap",
    ["world", "reason"],
)

# One increment per received grant_report (#786), whatever its disposition.
# `outcome` is applied or refused; `disposition` is settled, kept_owed,
# wrong_host, unmatched or undeclared. outcome="refused", disposition="kept_owed"
# is the count of grants a game refused.
link_grant_reports_total = Counter(
    "link_grant_reports_total",
    "Total number of grant_report frames received over the link",
    ["world", "outcome", "disposition"],
)

link_event_roundtrip_ms = Histogram(
    "link_event_roundtrip_ms",
    "Milliseconds from an event envelope's receipt to its ack being sent",
    ["world"],
    buckets=[5, 10, 25, 50, 100, 250, 500, 1000],
)

# Credited fires only, never decay: this counts proficiency earned by play, so
# folding decay adjustments in would make the total unreadable as either one.
skill_proficiency_updates_total = Counter(
    "skill_proficiency_updates_total",
    "Total number of granted-skill proficiency updates earned by motif fires",
    ["motif_id", "dormant"],
)

# Labelled by outcome only: a per-job or per-motif label would make the
# cardinality of this counter grow with play, and the question it answers --
# how often the model times out, errors, or answers in the wrong shape -- does
# not need either.
model_calls_total = Counter(
    "model_calls_total",
    "Total number of invention model calls, by outcome",
    ["outcome"],
)

# Buckets run to the live model timeout because a histogram whose last bucket
# sat below the timeout could not show the difference between slow and given
# up on.
model_call_latency_seconds = Histogram(
    "model_call_latency_seconds",
    "Invention model call latency in seconds",
    buckets=[0.1, 0.5, 1.0, 2.5, 5.0, 10.0, 30.0, 60.0, 120.0, 300.0],
)

# No labels: this is a fault condition, not a business dimension, so nothing
# needs to be sliced by it.
model_call_persist_failures_total = Counter(
    "model_call_persist_failures_total",
    "Failed writes of a model_call provenance row",
)

# One label per terminal status, for the same cardinality reason
# model_calls_total keeps: the question is how often mining produces a motif
# versus a duplicate, a refusal or nothing at all, and a per-actor or per-motif
# label would make the counter grow with play without answering it better.
mined_motifs_total = Counter(
    "mined_motifs_total",
    "Total number of model-mined motifs, by outcome",
    ["outcome"],
)

metrics_app = make_asgi_app()
