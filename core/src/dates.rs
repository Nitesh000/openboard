//! Calendar days in the user's time zone, for the agents' date filters and due dates. SQLite does the
//! date math (`date()`, `strftime()` with `localtime` and `utc`), so the core needs no date library.

use rusqlite::Connection;

use crate::error::CoreError;
use crate::model::{validate_date, validate_time};

fn sqlite() -> Result<Connection, CoreError> {
    Ok(Connection::open_in_memory()?)
}

/// Today in the local time zone, as `YYYY-MM-DD`.
pub(crate) fn today() -> Result<String, CoreError> {
    Ok(sqlite()?.query_row("SELECT date('now', 'localtime')", [], |row| row.get(0))?)
}

/// A day an agent or a person typed: `YYYY-MM-DD`, `today`, `yesterday`, `tomorrow`, or an offset from
/// today such as `-7d`, `+2w`, `3d` (days or weeks; no sign means from now on).
pub(crate) fn resolve_day(text: &str, today: &str) -> Result<String, CoreError> {
    let text = text.trim().to_lowercase();
    let invalid = || {
        CoreError::invalid(format!(
            "'{text}' is not a day. Use YYYY-MM-DD, today, yesterday, tomorrow, or an offset like -7d or +2w."
        ))
    };
    let days: i64 = match text.as_str() {
        "today" => 0,
        "yesterday" => -1,
        "tomorrow" => 1,
        _ if text.len() == 10 && text.as_bytes()[4] == b'-' => {
            validate_date(&text)?;
            return Ok(text);
        }
        _ => {
            let (number, unit) = text.split_at(text.len().saturating_sub(1));
            let per = match unit {
                "d" => 1,
                "w" => 7,
                _ => return Err(invalid()),
            };
            let number: i64 = number.strip_prefix('+').unwrap_or(number).parse().map_err(|_| invalid())?;
            number.checked_mul(per).filter(|days| days.abs() <= 36_500).ok_or_else(invalid)?
        }
    };
    Ok(sqlite()?.query_row("SELECT date(?1, ?2 || ' days')", rusqlite::params![today, days], |row| row.get(0))?)
}

/// A due date with an optional time: `2026-12-01`, `2026-12-01 14:30`, `2026-12-01T14:30`, or any day
/// `resolve_day` takes, like `tomorrow 09:00`.
pub(crate) fn resolve_due(text: &str, today: &str) -> Result<(String, Option<String>), CoreError> {
    let text = text.trim();
    // `T` only as in ISO `2026-12-01T14:30`, so `Tomorrow` stays a word.
    let split = text.split_once(' ').or_else(|| (text.find('T') == Some(10)).then(|| text.split_at(10)));
    let (day, time) = match split {
        Some((day, time)) => {
            let time = time.trim_start_matches('T').trim();
            (day, (!time.is_empty()).then(|| time.to_string()))
        }
        None => (text, None),
    };
    if let Some(time) = &time {
        validate_time(time)?;
    }
    Ok((resolve_day(day, today)?, time))
}

/// Milliseconds at local midnight starting `day`.
pub(crate) fn day_start_millis(day: &str) -> Result<i64, CoreError> {
    let seconds: i64 =
        sqlite()?.query_row("SELECT CAST(strftime('%s', ?1, 'utc') AS INTEGER)", [day], |row| row.get(0))?;
    Ok(seconds * 1000)
}

/// Milliseconds at local midnight ending `day`, so a range `..day` takes in all of it.
pub(crate) fn day_end_millis(day: &str) -> Result<i64, CoreError> {
    let next: String = sqlite()?.query_row("SELECT date(?1, '+1 day')", [day], |row| row.get(0))?;
    day_start_millis(&next)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn days_resolve_from_words_offsets_and_dates() {
        let today = "2026-12-09";
        assert_eq!(resolve_day("today", today).unwrap(), "2026-12-09");
        assert_eq!(resolve_day("Yesterday", today).unwrap(), "2026-12-08");
        assert_eq!(resolve_day("tomorrow", today).unwrap(), "2026-12-10");
        assert_eq!(resolve_day("-7d", today).unwrap(), "2026-12-02");
        assert_eq!(resolve_day("+2w", today).unwrap(), "2026-12-23");
        assert_eq!(resolve_day("30d", today).unwrap(), "2027-01-08");
        assert_eq!(resolve_day("2026-02-28", today).unwrap(), "2026-02-28");
        for bad in ["2026-02-30", "soon", "7", "-xd", "99999w", ""] {
            assert!(resolve_day(bad, today).is_err(), "{bad} should be refused");
        }
    }

    #[test]
    fn due_dates_take_an_optional_time() {
        let today = "2026-12-09";
        assert_eq!(resolve_due("2026-12-24", today).unwrap(), ("2026-12-24".into(), None));
        assert_eq!(resolve_due("2026-12-24 09:30", today).unwrap(), ("2026-12-24".into(), Some("09:30".into())));
        assert_eq!(resolve_due("2026-12-24T18:00", today).unwrap(), ("2026-12-24".into(), Some("18:00".into())));
        assert_eq!(resolve_due("Tomorrow 07:05", today).unwrap(), ("2026-12-10".into(), Some("07:05".into())));
        assert!(resolve_due("2026-12-24 25:00", today).is_err());
        assert!(resolve_due("2026-12-24 9:30", today).is_err());
    }

    #[test]
    fn a_day_spans_local_midnight_to_midnight() {
        let start = day_start_millis("2026-12-09").unwrap();
        let end = day_end_millis("2026-12-09").unwrap();
        // 24 hours, or 23 or 25 on a daylight-saving change.
        assert!((23 * 3_600_000..=25 * 3_600_000).contains(&(end - start)));
        assert_eq!(day_end_millis("2026-12-08").unwrap(), start);
    }
}
