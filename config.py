import os
from urllib.parse import quote_plus
from dotenv import load_dotenv

load_dotenv(override=False)

class Config:
    DEBUG = os.getenv('DEBUG', 'False') == 'True'

    POSTGRES_USER = os.getenv('POSTGRES_USER', 'user')
    POSTGRES_PASSWORD = os.getenv('POSTGRES_PASSWORD', 'password')
    POSTGRES_HOST = os.getenv('POSTGRES_HOST', 'localhost')
    POSTGRES_DB = os.getenv('POSTGRES_DB', 'dbname')
    POSTGRES_PORT = os.getenv('POSTGRES_PORT', '5432')
    # "prefer" for local/CI Postgres (no TLS); the cluster ConfigMap sets "verify-full" for RDS.
    POSTGRES_SSLMODE = os.getenv('POSTGRES_SSLMODE', 'prefer')
    # CA bundle path for verify-full; empty locally/CI, so no sslrootcert is added there.
    POSTGRES_SSLROOTCERT = os.getenv('POSTGRES_SSLROOTCERT', '')

    # Encode the password so URL separator characters (# % ? : &) in an
    # RDS-generated password are read as data, not as parts of the URL.
    SQLALCHEMY_DATABASE_URI = (
        f"postgresql://{POSTGRES_USER}:{quote_plus(POSTGRES_PASSWORD)}"
        f"@{POSTGRES_HOST}:{POSTGRES_PORT}/{POSTGRES_DB}"
        f"?sslmode={POSTGRES_SSLMODE}"
        + (f"&sslrootcert={POSTGRES_SSLROOTCERT}" if POSTGRES_SSLROOTCERT else "")
    )
    SQLALCHEMY_TRACK_MODIFICATIONS = False
    SQLALCHEMY_ENGINE_OPTIONS = {
        # Test each pooled connection with "SELECT 1" before use; replace it if dead
        # (stale after RDS failover, reboot or maintenance).
        'pool_pre_ping': True,
        # Passed to the PostgreSQL client (libpq) for every new connection, so a
        # request fails fast during an RDS outage instead of blocking the worker.
        'connect_args': {
            # Give up opening a connection after 5 seconds (default: no limit).
            'connect_timeout': 5,
            # Detect a silently dead connection: after 5s of silence, probe every
            # 2s; 3 unanswered probes (~11s) close the connection.
            'keepalives': 1,
            'keepalives_idle': 5,
            'keepalives_interval': 2,
            'keepalives_count': 3,
            # Close the connection if data sent to RDS is unacknowledged for 10s.
            'tcp_user_timeout': 10000,
            # RDS cancels any query that runs longer than 5 seconds.
            'options': '-c statement_timeout=5000',
        },
    }
