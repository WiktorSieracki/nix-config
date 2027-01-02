"""Starts the collector or the report. `python -I` leaves the script's own
directory out of the search path, and the working directory with it."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

if sys.argv[1:2] == ["--collect"]:
    import collect

    collect.main(*sys.argv[2:])
else:
    import report

    sys.exit(report.main())
