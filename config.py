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

    # Encode the password so URL separator characters (# % ? : &) in an
    # RDS-generated password are read as data, not as parts of the URL.
    SQLALCHEMY_DATABASE_URI = (
        f"postgresql://{POSTGRES_USER}:{quote_plus(POSTGRES_PASSWORD)}"
        f"@{POSTGRES_HOST}:{POSTGRES_PORT}/{POSTGRES_DB}"
    )
    SQLALCHEMY_TRACK_MODIFICATIONS = False
    # Test each pooled connection with "SELECT 1" before use; replace it if dead
    # (stale after RDS failover, reboot or maintenance).
    SQLALCHEMY_ENGINE_OPTIONS = {
        'pool_pre_ping': True,
    }
