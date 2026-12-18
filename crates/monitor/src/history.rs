use crate::Snapshot;
use anyhow::{Result, ensure};
use rusqlite::{Connection, params};
use serde::{Deserialize, Serialize};
use std::{path::Path, time::Duration};
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Point {
    pub timestamp_ms: u64,
    pub resolution_seconds: u32,
    pub cpu_percent: Option<f64>,
    pub free_bytes: Option<f64>,
    pub total_bytes: Option<u64>,
    pub samples: u64,
}
pub struct History(Connection);
impl History {
    pub fn open(path: &Path) -> Result<Self> {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        // Another reader or the single collector may create the same private
        // database concurrently. Validate the winning file below in every case.
        match options.open(path) {
            Ok(_) => {}
            Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error.into()),
        }
        ensure!(
            path.symlink_metadata()?.file_type().is_file(),
            "history symlink refused"
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            let metadata = path.symlink_metadata()?;
            ensure!(
                metadata.mode() & 0o077 == 0 && metadata.nlink() == 1,
                "history requires a private regular file"
            );
        }
        let mut db = Connection::open(path)?;
        db.busy_timeout(Duration::from_secs(2))?;
        // max_page_count is connection-local; keep the cap on readers/writers
        // without repeating schema DDL and journal-mode changes on every open.
        db.execute_batch("PRAGMA max_page_count=16384;")?;
        let version: u32 = db.query_row("PRAGMA user_version", [], |row| row.get(0))?;
        ensure!(version <= 2, "unsupported history schema");
        if version == 2 {
            return Ok(Self(db));
        }
        let journal: String = db.query_row("PRAGMA journal_mode", [], |row| row.get(0))?;
        ensure!(
            journal.eq_ignore_ascii_case("delete"),
            "unsupported history journal migration"
        );
        // Initialize/migrate once under a writer reservation. Recheck after the
        // lock: another opener may have completed the schema while we waited.
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let version: u32 = tx.query_row("PRAGMA user_version", [], |row| row.get(0))?;
        ensure!(version <= 2, "unsupported history schema");
        if version == 1 {
            let backup = path.with_extension("sqlite.pre-schema2");
            if !backup.exists() {
                let mut options = std::fs::OpenOptions::new();
                options.write(true).create_new(true);
                #[cfg(unix)]
                {
                    use std::os::unix::fs::OpenOptionsExt;
                    options.mode(0o600);
                }
                let mut output = options.open(&backup)?;
                let source = std::fs::File::open(path)?;
                ensure!(
                    source.metadata()?.len() <= 64 * 1024 * 1024,
                    "old history exceeds migration limit"
                );
                use std::io::Read;
                std::io::copy(&mut source.take(64 * 1024 * 1024), &mut output)?;
                output.sync_all()?;
            }
        }
        if version < 2 {
            tx.execute_batch("CREATE TABLE IF NOT EXISTS points(ts INTEGER NOT NULL,res INTEGER NOT NULL,cpu_sum REAL,cpu_n INTEGER NOT NULL,free_sum REAL,free_n INTEGER NOT NULL,total INTEGER,samples INTEGER NOT NULL,PRIMARY KEY(ts,res));CREATE TABLE IF NOT EXISTS metric_points(key TEXT NOT NULL,ts INTEGER NOT NULL,res INTEGER NOT NULL,sum REAL NOT NULL,lo REAL NOT NULL,hi REAL NOT NULL,n INTEGER NOT NULL,PRIMARY KEY(key,ts,res));CREATE INDEX IF NOT EXISTS metric_time ON metric_points(ts);CREATE TABLE IF NOT EXISTS alert_events(id INTEGER PRIMARY KEY,ts INTEGER NOT NULL,payload TEXT NOT NULL);PRAGMA user_version=2;")?;
        }
        tx.commit()?;
        Ok(Self(db))
    }
    pub fn append(&mut self, samples: &[Snapshot], now_ms: u64) -> Result<()> {
        ensure!(samples.len() <= 64, "batch too large");
        let now = i64::try_from(now_ms)?;
        for sample in samples {
            sample.validate()?;
            ensure!(
                sample.timestamp_ms <= now_ms,
                "future history sample refused"
            );
        }
        let tx = self.0.transaction()?;
        let pages: i64 = tx.query_row("PRAGMA page_count", [], |row| row.get(0))?;
        let free: i64 = tx.query_row("PRAGMA freelist_count", [], |row| row.get(0))?;
        if pages - free > 14000 {
            tx.execute("DELETE FROM metric_points WHERE rowid IN (SELECT rowid FROM metric_points ORDER BY ts ASC LIMIT 50000)",[])?;
        }

        for sample in samples {
            let cpu = sample.cpu.as_ref().map(|v| v.total.busy);
            let free = sample.memory.as_ref().map(|v| v.free_bytes as f64);
            let total = sample
                .memory
                .as_ref()
                .map(|v| i64::try_from(v.total_bytes))
                .transpose()?;
            tx.execute(
                "INSERT OR IGNORE INTO points VALUES(?1,1,?2,?3,?4,?5,?6,1)",
                params![
                    i64::try_from(sample.timestamp_ms)?,
                    cpu,
                    i64::from(cpu.is_some()),
                    free,
                    i64::from(free.is_some()),
                    total
                ],
            )?;
        }
        for sample in samples {
            for (key, value) in crate::series::values(sample)? {
                tx.execute(
                    "INSERT OR IGNORE INTO metric_points VALUES(?1,?2,1,?3,?3,?3,1)",
                    params![key, i64::try_from(sample.timestamp_ms)?, value],
                )?;
            }
        }
        for (from, to, age) in [
            (1, 300, 3600000i64),
            (300, 3600, 86400000i64),
            (3600, 21600, 7 * 86400000i64),
        ] {
            let width = i64::from(to) * 1000;
            tx.execute("INSERT INTO metric_points SELECT key,(ts/?1)*?1,?2,SUM(sum),MIN(lo),MAX(hi),SUM(n) FROM metric_points WHERE res=?3 AND ts<?4 GROUP BY key,(ts/?1)*?1 HAVING COUNT(*)>0 ON CONFLICT(key,ts,res) DO UPDATE SET sum=metric_points.sum+excluded.sum,lo=MIN(metric_points.lo,excluded.lo),hi=MAX(metric_points.hi,excluded.hi),n=metric_points.n+excluded.n",params![width,to,from,now.saturating_sub(age)])?;
            tx.execute(
                "DELETE FROM metric_points WHERE res=?1 AND ts<?2",
                params![from, now.saturating_sub(age)],
            )?;
        }
        tx.execute(
            "DELETE FROM metric_points WHERE ts<?1",
            [now.saturating_sub(30 * 86400000)],
        )?;
        tx.execute("DELETE FROM metric_points WHERE rowid IN (SELECT rowid FROM metric_points ORDER BY ts DESC LIMIT -1 OFFSET 250000)",[])?;
        for (from, to, age) in [(1, 60, 3600000i64), (60, 3600, 86400000i64)] {
            let width = i64::from(to) * 1000;
            tx.execute("INSERT INTO points SELECT (ts/?1)*?1,?2,SUM(cpu_sum),SUM(cpu_n),SUM(free_sum),SUM(free_n),MAX(total),SUM(samples) FROM points WHERE res=?3 AND ts<?4 GROUP BY (ts/?1)*?1 HAVING COUNT(*)>0 ON CONFLICT(ts,res) DO UPDATE SET cpu_sum=COALESCE(points.cpu_sum,0)+COALESCE(excluded.cpu_sum,0),cpu_n=points.cpu_n+excluded.cpu_n,free_sum=COALESCE(points.free_sum,0)+COALESCE(excluded.free_sum,0),free_n=points.free_n+excluded.free_n,total=COALESCE(excluded.total,points.total),samples=points.samples+excluded.samples",params![width,to,from,now.saturating_sub(age)])?;
            tx.execute(
                "DELETE FROM points WHERE res=?1 AND ts<?2",
                params![from, now.saturating_sub(age)],
            )?;
        }
        tx.execute(
            "DELETE FROM points WHERE ts<?1",
            [now.saturating_sub(30 * 86400000)],
        )?;
        tx.execute("DELETE FROM points WHERE rowid IN (SELECT rowid FROM points ORDER BY ts DESC LIMIT -1 OFFSET 10000)",[])?;
        tx.commit()?;
        Ok(())
    }
    pub fn range(&self, start: u64, end: u64, limit: usize) -> Result<Vec<Point>> {
        ensure!(
            start <= end && (1..=5000).contains(&limit),
            "invalid history range"
        );
        let mut query=self.0.prepare("SELECT ts,res,CASE WHEN cpu_n>0 THEN cpu_sum/cpu_n ELSE NULL END,CASE WHEN free_n>0 THEN free_sum/free_n ELSE NULL END,total,samples FROM points WHERE ts>=?1 AND ts<=?2 ORDER BY ts ASC LIMIT ?3")?;
        let values = query.query_map(
            params![
                i64::try_from(start)?,
                i64::try_from(end)?,
                i64::try_from(limit)?
            ],
            |row| {
                Ok(Point {
                    timestamp_ms: row
                        .get::<_, i64>(0)?
                        .try_into()
                        .map_err(|_| rusqlite::Error::InvalidQuery)?,
                    resolution_seconds: row.get(1)?,
                    cpu_percent: row.get(2)?,
                    free_bytes: row.get(3)?,
                    total_bytes: row
                        .get::<_, Option<i64>>(4)?
                        .map(u64::try_from)
                        .transpose()
                        .map_err(|_| rusqlite::Error::InvalidQuery)?,
                    samples: row
                        .get::<_, i64>(5)?
                        .try_into()
                        .map_err(|_| rusqlite::Error::InvalidQuery)?,
                })
            },
        )?;
        Ok(values.collect::<Result<Vec<_>, _>>()?)
    }
    /// Downsample at query time; weighted by valid sample count, never by buckets.
    pub fn series(&self, start: u64, end: u64, limit: usize) -> Result<Vec<Point>> {
        ensure!(
            start <= end && (1..=128).contains(&limit),
            "invalid series range"
        );
        let width = (end - start)
            .saturating_add(1)
            .div_ceil(limit as u64)
            .max(1000);
        let mut query=self.0.prepare("SELECT ((ts-?1)/?4)*?4+?1,MAX(res),SUM(cpu_sum)/NULLIF(SUM(cpu_n),0),SUM(free_sum)/NULLIF(SUM(free_n),0),MAX(total),SUM(samples) FROM points WHERE ts>=?1 AND ts<=?2 GROUP BY (ts-?1)/?4 ORDER BY 1 LIMIT ?3")?;
        let rows = query.query_map(
            params![
                i64::try_from(start)?,
                i64::try_from(end)?,
                limit as i64,
                i64::try_from(width)?
            ],
            |row| {
                Ok(Point {
                    timestamp_ms: row.get::<_, i64>(0)? as u64,
                    resolution_seconds: row.get::<_, u32>(1)?.max(width.div_ceil(1000) as u32),
                    cpu_percent: row.get(2)?,
                    free_bytes: row.get(3)?,
                    total_bytes: row.get::<_, Option<i64>>(4)?.map(|v| v as u64),
                    samples: row.get::<_, i64>(5)? as u64,
                })
            },
        )?;
        Ok(rows.collect::<Result<Vec<_>, _>>()?)
    }
    pub fn metric_series(
        &self,
        key: &str,
        start: u64,
        end: u64,
        limit: usize,
    ) -> Result<Vec<crate::series::SeriesPoint>> {
        ensure!(
            crate::series::valid_key(key) && start <= end && (1..=128).contains(&limit),
            "invalid metric range"
        );
        let width = (end - start)
            .saturating_add(1)
            .div_ceil(limit as u64)
            .max(1000);
        let mut query=self.0.prepare("SELECT ((ts-?2)/?5)*?5+?2,MAX(res),MIN(lo),SUM(sum)/SUM(n),MAX(hi),SUM(n) FROM metric_points WHERE key=?1 AND ts>=?2 AND ts<=?3 GROUP BY (ts-?2)/?5 ORDER BY 1 LIMIT ?4")?;
        let rows = query.query_map(
            params![
                key,
                i64::try_from(start)?,
                i64::try_from(end)?,
                limit as i64,
                i64::try_from(width)?
            ],
            |row| {
                Ok(crate::series::SeriesPoint {
                    timestamp_ms: row.get::<_, i64>(0)? as u64,
                    resolution_seconds: row.get::<_, u32>(1)?.max(width.div_ceil(1000) as u32),
                    minimum: row.get(2)?,
                    average: row.get(3)?,
                    maximum: row.get(4)?,
                    samples: row.get::<_, i64>(5)? as u64,
                })
            },
        )?;
        Ok(rows.collect::<Result<Vec<_>, _>>()?)
    }
    pub fn export_metrics(&self, limit: usize) -> Result<Vec<crate::series::ExportRow>> {
        ensure!((1..=5000).contains(&limit), "invalid metric export limit");
        let mut query = self.0.prepare(
            "SELECT key,ts,res,lo,sum/n,hi,n FROM metric_points ORDER BY ts DESC,key ASC LIMIT ?1",
        )?;
        let rows = query.query_map([limit as i64], |row| {
            Ok(crate::series::ExportRow {
                metric: row.get(0)?,
                point: crate::series::SeriesPoint {
                    timestamp_ms: row.get::<_, i64>(1)? as u64,
                    resolution_seconds: row.get(2)?,
                    minimum: row.get(3)?,
                    average: row.get(4)?,
                    maximum: row.get(5)?,
                    samples: row.get::<_, i64>(6)? as u64,
                },
            })
        })?;
        Ok(rows.collect::<Result<Vec<_>, _>>()?)
    }
    pub fn metrics_csv(&self, limit: usize) -> Result<String> {
        let mut output =
            String::from("metric,timestamp_ms,resolution_seconds,min,avg,max,samples\n");
        for row in self.export_metrics(limit)? {
            ensure!(crate::series::valid_key(&row.metric), "unsafe metric key");
            let p = row.point;
            output.push_str(&format!(
                "{},{},{},{},{},{},{}\n",
                row.metric,
                p.timestamp_ms,
                p.resolution_seconds,
                p.minimum,
                p.average,
                p.maximum,
                p.samples
            ));
        }
        Ok(output)
    }
    pub fn events(&self) -> Result<Vec<crate::alerts::Event>> {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_millis()
            .try_into()?;
        self.events_at(now)
    }
    fn events_at(&self, now: u64) -> Result<Vec<crate::alerts::Event>> {
        let mut query = self.0.prepare(
            "SELECT payload FROM alert_events WHERE ts>=?1 AND ts<=?2 ORDER BY id DESC LIMIT 128",
        )?;
        let rows = query.query_map(
            params![
                i64::try_from(now.saturating_sub(30 * 86400000))?,
                i64::try_from(now)?
            ],
            |row| row.get::<_, String>(0),
        )?;
        let mut result = Vec::new();
        for row in rows {
            result.push(serde_json::from_str(&row?)?);
        }
        Ok(result)
    }
    pub fn append_events(&mut self, events: &[crate::alerts::Event], now: u64) -> Result<()> {
        ensure!(events.len() <= 64, "event batch too large");
        let tx = self.0.transaction()?;
        for event in events {
            ensure!(
                event.timestamp_ms <= now && event.value.is_finite(),
                "invalid event timestamp/value"
            );
            let payload = serde_json::to_string(event)?;
            ensure!(payload.len() <= 1024, "event too large");
            tx.execute(
                "INSERT INTO alert_events(ts,payload) VALUES(?1,?2)",
                params![i64::try_from(event.timestamp_ms)?, payload],
            )?;
        }
        tx.execute(
            "DELETE FROM alert_events WHERE ts<?1",
            [i64::try_from(now.saturating_sub(30 * 86400000))?],
        )?;
        tx.execute("DELETE FROM alert_events WHERE id NOT IN (SELECT id FROM alert_events ORDER BY id DESC LIMIT 512)",[])?;
        tx.commit()?;
        Ok(())
    }
    pub fn clear(&mut self) -> Result<()> {
        self.0.execute_batch(
            "DELETE FROM points;DELETE FROM metric_points;DELETE FROM alert_events;",
        )?;
        Ok(())
    }
    pub fn csv(&self, start: u64, end: u64, limit: usize) -> Result<String> {
        let mut output = String::from(
            "timestamp_ms,resolution_seconds,cpu_percent,free_bytes,total_bytes,samples\n",
        );
        for p in self.range(start, end, limit)? {
            output.push_str(&format!(
                "{},{},{},{},{},{}\n",
                p.timestamp_ms,
                p.resolution_seconds,
                p.cpu_percent.map(|v| v.to_string()).unwrap_or_default(),
                p.free_bytes.map(|v| v.to_string()).unwrap_or_default(),
                p.total_bytes.map(|v| v.to_string()).unwrap_or_default(),
                p.samples
            ));
        }
        Ok(output)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    fn sample(ts: u64) -> Snapshot {
        Snapshot {
            version: 1,
            timestamp_ms: ts,
            cpu: None,
            memory: None,
            root_disk: None,
            volumes: None,
            disk_io: None,
            load_average: None,
            network: None,
            battery: None,
            collector_resources: None,
            hub_resources: None,
            host_processes: None,
            linux: None,
        }
    }
    #[test]
    fn numeric_volume_uuid_keeps_the_sample_and_excludes_mount_paths() -> Result<()> {
        let id = "12345678-9abc-4def-8012-3456789abcde";
        let mut point = sample(1000);
        point.volumes = Some(vec![crate::Volume {
            persistent_id: Some(id.into()),
            mount: "/Volumes/Private".into(),
            filesystem: "apfs".into(),
            total_bytes: 4096,
            available_bytes: 1024,
            read_only: false,
        }]);
        let dir = tempfile::tempdir()?;
        let mut history = History::open(&dir.path().join("history.sqlite"))?;
        history.append(std::slice::from_ref(&point), 2000)?;
        assert_eq!(history.range(0, 2000, 10)?.len(), 1);
        let key = format!("volumes.{id}.available_bytes");
        let values = crate::series::values(&point)?;
        assert_eq!(values.get(&key), Some(&1024.0));
        assert!(values.keys().all(|k| !k.contains("Private")));
        assert!(!crate::series::valid_key(id));
        for invalid in ["", "1.not-a-uuid", "/Volumes/Private"] {
            point.volumes.as_mut().unwrap()[0].persistent_id = Some(invalid.into());
            assert!(crate::series::values(&point).is_err());
        }
        Ok(())
    }

    #[test]
    fn event_read_retention_without_new_writes() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let mut history = History::open(&dir.path().join("events.sqlite"))?;
        let now = 40 * 86400000;
        let event = crate::alerts::Event {
            timestamp_ms: now,
            rule_id: "cpu".into(),
            metric: "cpu.total.busy".into(),
            state: "triggered".into(),
            value: 95.0,
        };
        history.append_events(std::slice::from_ref(&event), now)?;
        assert_eq!(history.events_at(now)?.len(), 1);
        assert_eq!(history.events_at(now + 30 * 86400000)?.len(), 1);
        assert!(history.events_at(now + 31 * 86400000)?.is_empty());
        assert!(history.events_at(now - 1)?.is_empty());
        assert!(history.append_events(&[event], now - 1).is_err());
        Ok(())
    }
    #[test]
    fn weighted_series_limits_and_private_file() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("history.sqlite");
        let mut history = History::open(&path)?;
        let mut samples = Vec::new();
        for (ts, cpu) in [(1000, 10.0), (2000, 30.0), (3000, 80.0)] {
            let mut point = sample(ts);
            let value = crate::Cpu {
                user: cpu,
                system: 0.0,
                idle: 100.0 - cpu,
                busy: cpu,
            };
            point.cpu = Some(crate::CpuSample {
                total: value.clone(),
                cores: vec![value],
            });
            samples.push(point);
        }
        history.append(&samples, 4000)?;
        let rows = history.series(0, 4000, 1)?;
        assert_eq!(rows.len(), 1);
        assert!((rows[0].cpu_percent.unwrap() - 40.0).abs() < 0.001);
        assert_eq!(rows[0].samples, 3);
        let generic = history.metric_series("cpu.total.busy", 0, 4000, 1)?;
        assert_eq!(generic.len(), 1);
        assert_eq!(generic[0].minimum, 10.0);
        assert_eq!(generic[0].maximum, 80.0);
        assert!((generic[0].average - 40.0).abs() < 0.001);
        assert_eq!(generic[0].samples, 3);
        assert!(history.metric_series("cpu;rm", 0, 4000, 10).is_err());
        assert!(history.metrics_csv(10)?.starts_with("metric,timestamp_ms"));
        assert!(history.series(0, 4000, 129).is_err());
        assert!(history.append(&vec![sample(0); 65], 4000).is_err());
        assert!(history.append(&[sample(5000)], 4000).is_err());
        drop(history);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644))?;
            assert!(History::open(&path).is_err());
        }
        Ok(())
    }
    #[test]
    fn schema_one_backup_is_private_and_retains_original_rows() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("history.sqlite");
        {
            let db = Connection::open(&path)?;
            db.execute_batch("PRAGMA user_version=1;CREATE TABLE points(ts INTEGER NOT NULL,res INTEGER NOT NULL,cpu_sum REAL,cpu_n INTEGER NOT NULL,free_sum REAL,free_n INTEGER NOT NULL,total INTEGER,samples INTEGER NOT NULL,PRIMARY KEY(ts,res));INSERT INTO points VALUES(1000,1,30,1,NULL,0,NULL,1);")?;
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))?;
        }
        let history = History::open(&path)?;
        assert_eq!(history.range(0, 2000, 10)?[0].cpu_percent, Some(30.0));
        let backup = path.with_extension("sqlite.pre-schema2");
        assert!(backup.exists());
        let db = Connection::open(backup)?;
        assert_eq!(
            db.query_row("PRAGMA user_version", [], |row| row.get::<_, u32>(0))?,
            1
        );
        assert_eq!(
            db.query_row("SELECT COUNT(*) FROM points", [], |row| row
                .get::<_, i64>(0))?,
            1
        );
        Ok(())
    }
    #[test]
    fn ready_schema_opens_while_another_writer_is_reserved() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("ready.sqlite");
        let first = History::open(&path)?;
        first.0.execute_batch("BEGIN IMMEDIATE")?;
        let second = History::open(&path)?;
        assert!(second.events()?.is_empty());
        assert_eq!(
            second
                .0
                .query_row("PRAGMA max_page_count", [], |row| row.get::<_, u32>(0))?,
            16384
        );
        first.0.execute_batch("ROLLBACK")?;
        Ok(())
    }
    #[test]
    fn concurrent_schema_one_migration_preserves_one_consistent_backup() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("migrate.sqlite");
        {
            let db = Connection::open(&path)?;
            db.execute_batch("PRAGMA user_version=1;CREATE TABLE points(ts INTEGER NOT NULL,res INTEGER NOT NULL,cpu_sum REAL,cpu_n INTEGER NOT NULL,free_sum REAL,free_n INTEGER NOT NULL,total INTEGER,samples INTEGER NOT NULL,PRIMARY KEY(ts,res));INSERT INTO points VALUES(1000,1,30,1,NULL,0,NULL,1);")?;
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))?;
        }
        let barrier = std::sync::Arc::new(std::sync::Barrier::new(8));
        let workers: Vec<_> = (0..8)
            .map(|_| {
                let path = path.clone();
                let barrier = barrier.clone();
                std::thread::spawn(move || -> Result<()> {
                    barrier.wait();
                    let history = History::open(&path)?;
                    ensure!(
                        history.range(0, 2000, 10)?.len() == 1,
                        "migration lost data"
                    );
                    Ok(())
                })
            })
            .collect();
        for worker in workers {
            worker.join().expect("migration worker panicked")?;
        }
        let backup = Connection::open(path.with_extension("sqlite.pre-schema2"))?;
        assert_eq!(
            backup.query_row("PRAGMA user_version", [], |row| row.get::<_, u32>(0))?,
            1
        );
        assert_eq!(
            backup.query_row("SELECT COUNT(*) FROM points", [], |row| row
                .get::<_, u32>(0))?,
            1
        );
        Ok(())
    }
    #[test]
    fn concurrent_first_open_never_loses_the_private_database() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("shared.sqlite");
        let barrier = std::sync::Arc::new(std::sync::Barrier::new(8));
        let workers: Vec<_> = (0..8)
            .map(|_| {
                let path = path.clone();
                let barrier = barrier.clone();
                std::thread::spawn(move || -> Result<()> {
                    barrier.wait();
                    let history = History::open(&path)?;
                    ensure!(history.events()?.is_empty(), "unexpected initial event");
                    Ok(())
                })
            })
            .collect();
        for worker in workers {
            worker.join().expect("history worker panicked")?;
        }
        Ok(())
    }
    #[test]
    fn null_retention_range_and_reopen() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("metrics.sqlite");
        let mut history = History::open(&path)?;
        let now = 40 * 86400000;
        history.append(
            &[
                sample(now - 31 * 86400000),
                sample(now - 2 * 86400000),
                sample(now - 2 * 3600000),
                sample(now),
            ],
            now,
        )?;
        let rows = history.range(0, now, 100)?;
        assert_eq!(rows.len(), 3);
        assert!(rows.iter().all(|p| p.cpu_percent.is_none()));
        assert!(rows.iter().any(|p| p.resolution_seconds == 3600));
        assert!(rows.iter().any(|p| p.resolution_seconds == 60));
        assert!(history.range(2, 1, 10).is_err());
        assert!(history.range(0, now, 5001).is_err());
        assert!(history.csv(0, now, 100)?.starts_with("timestamp_ms"));
        drop(history);
        let mut history = History::open(&path)?;
        assert_eq!(history.range(0, now, 100)?.len(), 3);
        history.clear()?;
        assert!(history.range(0, now, 100)?.is_empty());
        Ok(())
    }
}
