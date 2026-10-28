# Testing Guide

This template includes a comprehensive test suite with production-grade coverage patterns. This guide explains the testing architecture and how to extend it.

## Test Architecture

### Test Infrastructure

Tests use:
- **pytest**: Test framework with asyncio support
- **pytest-docker**: Automatically spins up Postgres via docker-compose.yml
- **pytest-alembic**: Integration with Alembic for schema validation
- **httpx**: Async HTTP client for API testing
- **Real Database**: Tests use real Postgres, not SQLite mocks

### Test Fixture Setup (conftest.py)

**Key fixtures:**

- `database_url` (session): Waits for Docker Postgres and returns a
  worker-specific connection URL
- `alembic_config` (session): Configures Alembic for migrations
- `alembic_engine` (session): Sync engine for running migrations
- `migrated_database` (session): Applies migrations once per xdist worker
- `engine` (function): Per-test async SQLAlchemy engine with a small connection
  pool tied to that test's event loop
- `session_maker` (function): Factory for creating test sessions
- `reset_db` (autouse): Truncates model tables with one Postgres command before
  each integration test
- `default_auth_user_in_org` (autouse): Seeds the default auth user, org, and
  membership after each reset
- `client` (function): AsyncClient with session dependency override

`pytest` runs with pytest-xdist's `-n auto` setting from `pyproject.toml`. Each
worker uses its own database. The per-test engine keeps asyncpg connections on
the event loop that created them. Capture CLI tests use a no-pool global session
maker because the CLI starts a separate event loop in a worker thread.

Every test has a 300 s `pytest-timeout` (signal method), set in `pyproject.toml`.
A hung test fails with its own name instead of stalling the run. Override it with
`@pytest.mark.timeout(n)` only for a test that is legitimately slower. Never
assume `asyncio.wait_for` bounds a drain or any loop that can spin without
yielding: a non-yielding loop cannot be interrupted by it (#899).

**Why real database?**
- Tests database layer directly (finds N+1 queries, constraint violations)
- Validates schema matches ORM definitions
- Catches migration bugs early
- More realistic than mocked SQLite

## Test Organization

### Test Structure: AAA Pattern

All tests follow Arrange-Act-Assert with blank lines:

```python
@pytest.mark.asyncio
async def test_create_user_with_valid_data(client: AsyncClient) -> None:
    """Create user with valid data returns 201."""
    # Arrange
    payload = {"name": "Jane Doe", "email": "jane@example.com"}

    # Act
    response = await client.post("/users", json=payload)

    # Assert
    assert response.status_code == HTTPStatus.CREATED
    data = response.json()
    assert data["name"] == "Jane Doe"
```

### Test Organization by Feature

Each module has test classes organizing related tests:

**test_users.py:**
- `TestUserCRUD`: CRUD operations (create, read, update, delete)
- `TestUserOrganizationRelationship`: Relationship expansion, N+1 prevention
- `TestActivityLogging`: Audit trail recording
- `TestValidation`: Input validation (email format, length limits)

**test_organizations.py:**
- `TestOrganizationCRUD`: Create, read, update, delete
- `TestOrganizationUserRelationship`: Related users expansion
- `TestActivityLogging`: Audit trail

**test_memberships.py:**
- `TestMembershipCRUD`: Create, read, delete
- `TestMembershipConstraints`: Uniqueness, foreign key validation
- `TestCascadeDelete`: Deleting users/orgs cascades to memberships

**test_documents.py:**
- `TestDocumentUpload`: File upload with size validation
- `TestDocumentDownload`: File download and streaming
- `TestValidation`: Filename, content-type requirements

**test_health.py:**
- `TestHealth`: Database connectivity checks
- `TestPing`: Liveness probe

**test_migrations.py:**
- `TestMigrations`: Upgrade/downgrade cycles
- `TestSchemaDrift`: ORM models match database schema

## Test Coverage Categories

### 1. Happy Path Tests

Normal operation, valid inputs:

```python
async def test_create_user_success(client: AsyncClient) -> None:
    """Create user with valid data returns 201."""
    response = await client.post("/users", json={...})
    assert response.status_code == HTTPStatus.CREATED
    # Validate response structure
```

### 2. Validation Error Tests

Invalid inputs, expected 422 responses:

```python
async def test_create_user_invalid_email(client: AsyncClient) -> None:
    """Create user with invalid email returns 422."""
    response = await client.post(
        "/users",
        json={
            "name": "Jane",
            "email": "not-an-email",  # Invalid
        },
    )
    assert response.status_code == HTTPStatus.UNPROCESSABLE_ENTITY
    # Validate error detail mentions email
```

### 3. Not Found Tests

Resource not found, expected 404 responses:

```python
async def test_get_user_not_found(client: AsyncClient) -> None:
    """Get non-existent user returns 404."""
    response = await client.get(f"/users/{uuid4()}")
    assert response.status_code == HTTPStatus.NOT_FOUND
```

### 4. Constraint Tests

Database constraints enforced:

```python
async def test_create_duplicate_membership(client: AsyncClient) -> None:
    """Creating duplicate membership violates unique constraint."""
    # Create user and org
    # Create membership (succeeds)
    # Try duplicate (fails with 400 or constraint error)
```

### 5. Relationship Tests

Related data properly expanded:

```python
async def test_user_read_includes_organizations(client: AsyncClient) -> None:
    """User response includes related organizations."""
    # Create user, org, membership
    # Get user
    # Assert organizations list populated
```

### 6. N+1 Prevention Tests

List endpoints don't have N+1 query problems:

```python
async def test_list_users_includes_organizations_efficiently(client: AsyncClient) -> None:
    """List users response includes organizations (batch loaded)."""
    # Create multiple users with organizations
    # List users
    # Assert all organizations populated (via batch loading, not N queries)
```

### 7. Cascade Tests

Foreign key cascades work correctly:

```python
async def test_delete_user_cascades_to_memberships(client: AsyncClient) -> None:
    """Deleting user cascades delete to memberships."""
    # Create user with memberships
    # Delete user
    # Assert memberships also deleted
```

### 8. Pagination Tests

Pagination parameters respected:

```python
async def test_list_users_respects_page_size(client: AsyncClient) -> None:
    """List respects pagination_page_size_max setting."""
    # Create 5 users
    # Request with size=1000 (over max)
    # Assert 422 validation error
```

## Running Tests

### Run all tests
```bash
uv run pytest
```

### Run specific file
```bash
uv run pytest isekai_oracle/tests/integration/test_users.py
```

### Run specific test
```bash
uv run pytest isekai_oracle/tests/integration/test_users.py::TestUserCRUD::test_create_user_success
```

### Run with coverage
```bash
uv run pytest --cov=isekai_oracle --cov-report=html
```

### Run specific test class
```bash
uv run pytest isekai_oracle/tests/integration/test_users.py::TestUserCRUD
```

### Watch mode (requires pytest-watch)
```bash
uv run pytest-watch isekai_oracle/tests/
```

## Coverage Expectations

### Minimum Coverage Targets
- **Overall**: 90% line coverage (CI gate)
- **API endpoints**: 80% (every endpoint tested for happy path + common errors)
- **Business logic**: 85% (all paths, edge cases)
- **Critical operations**: 90% (auth, payments, data validation)

### What's OK to Skip
- Framework code (FastAPI decorators, Pydantic internals)
- Third-party library code
- Configuration files
- Database migrations (tested via pytest-alembic)
- Development-only scripts

### Coverage Report
```bash
uv run pytest --cov=isekai_oracle --cov-report=term-missing
# Shows which lines aren't covered
```

## Adding New Tests

When adding a new endpoint:

1. **Create test in appropriate file** (test_<resource>.py)
2. **Add test class** if needed (TestNewResource)
3. **Write tests for:**
   - Happy path (201/200 success)
   - Validation errors (422)
   - Not found (404)
   - Constraints (400)
   - Edge cases (empty input, very long strings, etc.)
4. **Use fixtures** for shared setup
5. **Follow AAA pattern** with blank lines between sections
6. **Use HTTPStatus enums** for status codes
7. **Validate response structure** (not just status code)

### Test Template

```python
@pytest.mark.asyncio
async def test_endpoint_behavior(client: AsyncClient) -> None:
    """Brief description of what is tested and expected result."""
    # Arrange - set up data
    payload = {...}

    # Act - make the request
    response = await client.post("/endpoint", json=payload)

    # Assert - verify result
    assert response.status_code == HTTPStatus.CREATED
    data = response.json()
    assert data["field"] == expected_value
```

## Debugging Test Failures

### See detailed output
```bash
uv run pytest -vv isekai_oracle/tests/test_file.py::test_name
```

### Print debug info
```python
async def test_something(client: AsyncClient) -> None:
    response = await client.post(...)
    print(f"Status: {response.status_code}")
    print(f"Body: {response.json()}")
    assert ...
```

### Run with database echo
```bash
SQLALCHEMY_ECHO=true uv run pytest isekai_oracle/tests/integration/test_users.py
```

### Check database state during test
```python
async def test_something(session_maker: async_sessionmaker) -> None:
    # ... test code ...
    # Check database state
    async with session_maker() as session:
        result = await session.execute(select(User))
        users = result.scalars().all()
        print(f"Users in DB: {users}")
```

## Common Test Patterns

### Testing with relationships
```python
async def test_user_with_organizations(client: AsyncClient) -> None:
    # Create user
    user = await client.post("/users", json={...}).json()
    # Create org
    org = await client.post("/organizations", json={...}).json()
    # Create membership
    await client.post("/memberships", json={"user_id": user["id"], "organization_id": org["id"]})
    # Get user - should include organizations
    response = await client.get(f"/users/{user['id']}")
    assert len(response.json()["organizations"]) == 1
```

### Testing error scenarios
```python
async def test_create_with_missing_field(client: AsyncClient) -> None:
    response = await client.post(
        "/users",
        json={
            "name": "Jane"  # Missing email
        },
    )
    assert response.status_code == HTTPStatus.UNPROCESSABLE_ENTITY
    error = response.json()
    assert "email" in error["detail"][0]["loc"]
```

### Testing cascade deletes
```python
async def test_cascade_deletes_memberships(client: AsyncClient) -> None:
    # Create related data
    user_id = (await client.post("/users", json={...})).json()["id"]
    org_id = (await client.post("/organizations", json={...})).json()["id"]
    await client.post("/memberships", json={...})

    # Delete user
    await client.delete(f"/users/{user_id}")

    # Verify memberships deleted (by trying to find them)
    # This depends on whether you expose a list endpoint for memberships
```

## Performance Testing Patterns

Budget a CPU-bound loop in CPU time (`time.process_time()`), not wall-clock
time, and allow a few attempts so one noisy run does not fail the suite. The
suite runs under pytest-xdist on a shared host, and the coverage gate makes
loops several times slower, so a single wall-clock measurement mostly measures
the scheduler (#426). A real regression is over budget on every attempt.

Size a budget from CI measurements under coverage, not from local runs: the
same loop took about 0.5 CPU seconds uncovered locally but 1.5 to 3.3 CPU
seconds per attempt on the CI runner, which comes in a fast and a slow flavor
(#463). Return every attempt's CPU seconds so a failure shows the numbers to
resize from.

```python
import time
from collections.abc import Callable


def _cpu_seconds_per_attempt(work: Callable[[], object], budget_s: float, attempts: int) -> list[float]:
    """CPU seconds of each run of ``work``, stopping at the first under ``budget_s``."""
    if attempts < 1:
        raise ValueError(f"attempts must be at least 1, got {attempts}")
    spent: list[float] = []
    for _ in range(attempts):
        started = time.process_time()
        work()
        spent.append(time.process_time() - started)
        if spent[-1] < budget_s:
            break
    return spent


@pytest.mark.slow
def test_simulation_finishes_inside_the_budget() -> None:
    """A thousand simulated fights should use under 7 CPU seconds (2x the slowest CI attempt)."""
    spent = _cpu_seconds_per_attempt(lambda: fight.simulate(None, "dodge_strike", tier=0, seed=1, n=1000), 7.0, 3)
    assert spent[-1] < 7.0, ", ".join(f"{s:.2f}" for s in spent)
```

See `isekai_oracle/tests/unit/balance/test_performance.py` for the full example,
including self-tests of the helper.

## CI/CD Integration

When running in CI/CD:

```bash
# Run all checks
uv run ruff check .
uv run ruff format --check .
uv run mypy --strict isekai_oracle
uv run pytest --cov=isekai_oracle

# Generate coverage report
uv run pytest --cov=isekai_oracle --cov-report=xml  # For CI upload
```

Tests should:
- Pass with zero failures
- Have 90%+ coverage
- Work in parallel with pytest-xdist (`-n auto` from `pyproject.toml`)
- Allow runtime to vary with the CI runner and Docker Postgres startup time

## Further Reading

- [pytest documentation](https://docs.pytest.org/)
- [httpx async client](https://www.python-httpx.org/)
- [pytest-asyncio](https://github.com/pytest-dev/pytest-asyncio)
- [sqlalchemy async](https://docs.sqlalchemy.org/en/20/orm/extensions/asyncio.html)
