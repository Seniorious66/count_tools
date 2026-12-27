"""Read-only SQLite validation for schema 10 live events and group metadata."""
import re


_DATE_RE = re.compile(r'^\d{4}-\d{2}-\d{2}$')
_DECIMAL_RE = re.compile(r'^\d+(\.\d{1,4})?$')


def verify_events(db):
    required = {
        'cheki_events': (
            'id', 'title', 'occurred_on', 'venue', 'open_time', 'start_time',
            'poster_thumb_path', 'poster_original_path', 'poster_remote_ref',
            'poster_archived_at', 'interested', 'ticket_purchased',
            'ticket_price_raw', 'attended', 'parse_model_label', 'note',
            'created_at', 'updated_at', 'revision', 'ext_json',
        ),
        'cheki_event_slots': (
            'id', 'event_id', 'sort_order', 'kind', 'raw_name', 'group_id',
            'match_kind', 'live_start_min', 'live_end_min', 'meet_start_min',
            'meet_end_min', 'starred',
        ),
        'cheki_event_revisions': (
            'id', 'event_id', 'operation_id', 'action', 'before_json',
            'after_json', 'created_at',
        ),
        'cheki_group_meta': (
            'group_id', 'short_name', 'origin', 'source_event_id', 'updated_at',
        ),
    }
    tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    counts = {}
    for table, cols in required.items():
        if table not in tables:
            raise ValueError(f'Missing schema10 table: {table}')
        actual = {r[1] for r in db.execute(f'PRAGMA table_info("{table}")')}
        if not set(cols) <= actual:
            raise ValueError(f'Missing columns in {table}')
        if db.execute(f'PRAGMA foreign_key_check("{table}")').fetchall():
            raise ValueError(f'Foreign key violation in {table}')
        counts[table] = db.execute(f'SELECT COUNT(*) FROM "{table}"').fetchone()[0]

    for row in db.execute('SELECT id, title, occurred_on, ticket_price_raw, revision FROM cheki_events'):
        ev_id, title, day, price, rev = row
        if not isinstance(ev_id, str) or not ev_id.strip() or not isinstance(title, str) or not title.strip():
            raise ValueError('Invalid cheki_events identity')
        if day is not None and (not isinstance(day, str) or not _DATE_RE.fullmatch(day)):
            raise ValueError('Invalid cheki_events occurred_on')
        if price is not None and (not isinstance(price, str) or not _DECIMAL_RE.fullmatch(price)):
            raise ValueError('Invalid cheki_events ticket_price_raw')
        if type(rev) is not int or rev < 1:
            raise ValueError('Invalid cheki_events revision')

    for row in db.execute(
        'SELECT kind, match_kind, live_start_min, live_end_min, meet_start_min, meet_end_min FROM cheki_event_slots'
    ):
        kind, match_kind, ls, le, ms, me = row
        if kind not in ('group', 'interlude'):
            raise ValueError('Invalid cheki_event_slots kind')
        if match_kind not in ('matched', 'auto_created', 'manual', 'none'):
            raise ValueError('Invalid cheki_event_slots match_kind')
        for val in (ls, le, ms, me):
            if val is not None and (type(val) is not int or val < 0):
                raise ValueError('Invalid cheki_event_slots extended minutes')

    for row in db.execute('SELECT origin FROM cheki_group_meta'):
        if row[0] not in ('manual', 'event_parse'):
            raise ValueError('Invalid cheki_group_meta origin')

    return counts
