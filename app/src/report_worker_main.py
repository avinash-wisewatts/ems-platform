"""Entry point of the `report-worker` compose service (Reports -> Create report, ADR-025).

    python -m src.report_worker_main

Runs only where Create report is enabled (EMS_SITE_REPORTS_ENABLED, or
EMS_REPORTS_ENABLED where that is unset);
otherwise it logs and idles so a mistakenly started container does nothing.
Database credentials come from app/.env, overridden by app/report-worker.env
where that exists: the least-privilege ems_report_worker role (migration 337),
required wherever the staging-only Reports export is off, i.e. on production
(A92). Staging may use ems_app (A91).
"""

from __future__ import annotations

import asyncio
import logging
import os
import signal

from src.config import Settings, get_settings
from src.database import close_database_pool, open_database_pool
from src.site_report_worker import SiteReportWorker


RESTRICTED_ROLE = "ems_report_worker"


def idle_reason(settings: Settings) -> str | None:
    """Why this process must not generate reports, or None."""
    if not settings.create_report_enabled:
        return "Create report is off (EMS_SITE_REPORTS_ENABLED / EMS_REPORTS_ENABLED)"
    if not settings.reports_enabled and settings.db_user != RESTRICTED_ROLE:
        return f"EMS_APP_DB_USER must be {RESTRICTED_ROLE} (ADR-025 A92; set it in app/report-worker.env)"
    return None


async def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    log = logging.getLogger("report_worker_main")
    settings = get_settings()
    heartbeat = os.environ.get("EMS_REPORT_WORKER_HEARTBEAT_FILE")
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            loop.add_signal_handler(sig, stop.set)
        except NotImplementedError:   # pragma: no cover (Windows)
            pass
    worker = SiteReportWorker(heartbeat_file=heartbeat)
    reason = idle_reason(settings)
    if reason:
        log.warning("%s: the report worker stays idle.", reason)
        while not stop.is_set():
            worker.beat()
            try:
                await asyncio.wait_for(stop.wait(), timeout=60)
            except asyncio.TimeoutError:
                pass
        return
    await open_database_pool()
    task = asyncio.create_task(worker.run_forever(), name="site-report-worker")
    try:
        await stop.wait()
    finally:
        task.cancel()
        try:
            await task
        except asyncio.CancelledError:
            pass
        await close_database_pool()
        log.info("report worker stopped")


if __name__ == "__main__":
    asyncio.run(main())
