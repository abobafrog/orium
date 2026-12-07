//! Pure rule evaluation uses monotonic elapsed milliseconds; missing != normal.
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Direction {
    Above,
    Below,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Rule {
    pub id: String,
    pub metric: String,
    pub direction: Direction,
    pub threshold: f64,
    pub hysteresis: f64,
    pub duration_seconds: u32,
    pub cooldown_seconds: u32,
    pub recovery: bool,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Rules {
    pub version: u8,
    pub rules: Vec<Rule>,
}
impl Rules {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            self.version == 1 && self.rules.len() <= 32,
            "invalid rules configuration"
        );
        let mut ids = std::collections::BTreeSet::new();
        for rule in &self.rules {
            ensure!(
                !rule.id.is_empty()
                    && rule.id.len() <= 32
                    && rule
                        .id
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'-')
                    && ids.insert(&rule.id),
                "invalid/duplicate rule identity"
            );
            ensure!(
                crate::series::valid_key(&rule.metric),
                "invalid rule metric"
            );
            ensure!(
                rule.threshold.is_finite()
                    && rule.hysteresis.is_finite()
                    && rule.hysteresis >= 0.0
                    && (rule.threshold - rule.hysteresis).is_finite()
                    && (rule.threshold + rule.hysteresis).is_finite()
                    && rule.duration_seconds <= 86400
                    && (30..=86400).contains(&rule.cooldown_seconds),
                "invalid rule threshold/timing"
            );
        }
        Ok(())
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Event {
    pub timestamp_ms: u64,
    pub rule_id: String,
    pub metric: String,
    pub state: String,
    pub value: f64,
}
#[derive(Default)]
struct State {
    since: Option<u64>,
    active: bool,
    last_event: Option<u64>,
    last_seen: Option<u64>,
    signature: String,
}
#[derive(Default)]
pub struct Engine {
    states: BTreeMap<String, State>,
}
impl Engine {
    pub fn evaluate(
        &mut self,
        rules: &Rules,
        values: &BTreeMap<String, f64>,
        elapsed_ms: u64,
        timestamp_ms: u64,
    ) -> Result<Vec<Event>> {
        rules.validate()?;
        self.states
            .retain(|id, _| rules.rules.iter().any(|r| &r.id == id));
        let mut events = Vec::new();
        for rule in &rules.rules {
            let state = self.states.entry(rule.id.clone()).or_default();
            let signature = serde_json::to_string(rule)?;
            if state.signature != signature {
                *state = State {
                    signature,
                    ..Default::default()
                };
            }
            let Some(value) = values.get(&rule.metric).filter(|v| v.is_finite()) else {
                state.since = None;
                state.last_seen = None;
                continue;
            };
            if state
                .last_seen
                .is_some_and(|last| elapsed_ms < last || elapsed_ms - last > 120000)
            {
                state.since = None;
            }
            state.last_seen = Some(elapsed_ms);
            let over = match rule.direction {
                Direction::Above => *value > rule.threshold,
                Direction::Below => *value < rule.threshold,
            };
            let normal = match rule.direction {
                Direction::Above => *value <= rule.threshold - rule.hysteresis,
                Direction::Below => *value >= rule.threshold + rule.hysteresis,
            };
            if !state.active {
                if over {
                    let since = *state.since.get_or_insert(elapsed_ms);
                    if elapsed_ms.saturating_sub(since) >= u64::from(rule.duration_seconds) * 1000
                        && state.last_event.is_none_or(|last| {
                            elapsed_ms.saturating_sub(last)
                                >= u64::from(rule.cooldown_seconds) * 1000
                        })
                    {
                        state.active = true;
                        state.last_event = Some(elapsed_ms);
                        events.push(Event {
                            timestamp_ms,
                            rule_id: rule.id.clone(),
                            metric: rule.metric.clone(),
                            state: "triggered".into(),
                            value: *value,
                        });
                    }
                } else {
                    state.since = None;
                }
            } else if normal {
                state.active = false;
                state.since = None;
                if rule.recovery {
                    events.push(Event {
                        timestamp_ms,
                        rule_id: rule.id.clone(),
                        metric: rule.metric.clone(),
                        state: "recovered".into(),
                        value: *value,
                    });
                }
            }
        }
        Ok(events)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn gaps_and_rule_changes_require_fresh_duration() -> Result<()> {
        let mut rules = Rules {
            version: 1,
            rules: vec![Rule {
                id: "cpu".into(),
                metric: "cpu.total.busy".into(),
                direction: Direction::Above,
                threshold: 90.0,
                hysteresis: 10.0,
                duration_seconds: 10,
                cooldown_seconds: 60,
                recovery: true,
            }],
        };
        let mut engine = Engine::default();
        let values = BTreeMap::from([("cpu.total.busy".into(), 95.0)]);
        assert!(engine.evaluate(&rules, &values, 0, 0)?.is_empty());
        assert!(engine.evaluate(&rules, &values, 130000, 1)?.is_empty());
        rules.rules[0].threshold = 94.0;
        assert!(engine.evaluate(&rules, &values, 140000, 2)?.is_empty());
        assert_eq!(engine.evaluate(&rules, &values, 150000, 3)?.len(), 1);
        rules.rules[0].threshold = f64::MAX;
        rules.rules[0].hysteresis = f64::MAX;
        assert!(rules.validate().is_err());
        Ok(())
    }
    #[test]
    fn duration_hysteresis_missing_recovery_and_cooldown() -> Result<()> {
        let rules = Rules {
            version: 1,
            rules: vec![Rule {
                id: "cpu".into(),
                metric: "cpu.total.busy".into(),
                direction: Direction::Above,
                threshold: 90.0,
                hysteresis: 10.0,
                duration_seconds: 10,
                cooldown_seconds: 60,
                recovery: true,
            }],
        };
        let mut engine = Engine::default();
        let mut values = BTreeMap::from([("cpu.total.busy".into(), 95.0)]);
        assert!(engine.evaluate(&rules, &values, 0, 1)?.is_empty());
        assert_eq!(engine.evaluate(&rules, &values, 10000, 2)?.len(), 1);
        assert!(engine.evaluate(&rules, &values, 20000, 3)?.is_empty());
        values.clear();
        assert!(engine.evaluate(&rules, &values, 30000, 4)?.is_empty());
        values.insert("cpu.total.busy".into(), 85.0);
        assert!(engine.evaluate(&rules, &values, 40000, 5)?.is_empty());
        values.insert("cpu.total.busy".into(), 79.0);
        assert_eq!(
            engine.evaluate(&rules, &values, 45000, 6)?[0].state,
            "recovered"
        );
        values.insert("cpu.total.busy".into(), 95.0);
        assert!(engine.evaluate(&rules, &values, 50000, 7)?.is_empty());
        assert!(engine.evaluate(&rules, &values, 60000, 8)?.is_empty());
        assert_eq!(engine.evaluate(&rules, &values, 70000, 9)?.len(), 1);
        Ok(())
    }
}
