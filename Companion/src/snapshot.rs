use anyhow::{Result, bail, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{fs, io::Write, path::PathBuf};

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Summary {
    exercise: String,
    sets: u64,
    sessions: u64,
    best_kg: f64,
    best_reps: u64,
}

pub struct Snapshot {
    rows: Vec<(String, Summary)>,
    totals: Value,
    drafts: Option<PathBuf>,
}

impl Snapshot {
    pub fn load(path: &str, drafts: Option<PathBuf>) -> Result<Self> {
        ensure!(
            drafts.as_ref().is_none_or(|d| d.is_dir()),
            "Choose an existing drafts directory"
        );
        let rows: Vec<Summary> = serde_json::from_slice(&fs::read(path)?)?;
        let sets = rows
            .iter()
            .try_fold(0u64, |n, r| n.checked_add(r.sets))
            .ok_or_else(|| anyhow::anyhow!("Invalid set total"))?;
        let totals = json!({"exercises":rows.len(),"sets":sets});
        Ok(Self {
            rows: rows
                .into_iter()
                .map(|r| (r.exercise.to_lowercase(), r))
                .collect(),
            totals,
            drafts,
        })
    }

    pub fn call(&self, method: &str, args: Value) -> Result<Value> {
        match method {
            "training_totals" => Ok(self.totals.clone()),
            "search_exercises" => {
                let query = args["query"]
                    .as_str()
                    .unwrap_or_default()
                    .trim()
                    .to_lowercase();
                let offset = args["offset"].as_u64().unwrap_or_default() as usize;
                let rows: Vec<_> = self
                    .rows
                    .iter()
                    .filter(|(name, _)| name.contains(&query))
                    .skip(offset)
                    .take(25)
                    .map(|(_, r)| r)
                    .collect();
                Ok(json!({"result":rows}))
            }
            "propose_routine" => {
                let mut text = String::new();
                for lift in args["exercises"].as_array().unwrap() {
                    let name = lift["name"].as_str().unwrap().trim();
                    let reps = lift["reps"].as_f64().unwrap();
                    let upper = lift["maxReps"].as_f64().unwrap_or(reps);
                    ensure!(
                        !name.is_empty() && upper >= reps,
                        "Check name and rep range"
                    );
                    let target = if reps == upper {
                        reps.to_string()
                    } else {
                        format!("{reps}-{upper}")
                    };
                    let sets = lift["sets"].as_f64().unwrap_or(1.);
                    let kg = lift["kg"].as_f64().unwrap();
                    text.push_str(&format!("{name} {sets}x{target} @ {kg:.3} kg\n"));
                }
                ensure!(text.len() <= 32768, "Draft exceeds 32 KiB");
                let file = format!("Move Routine {}.txt", uuid::Uuid::new_v4());
                let dir = self.drafts.as_ref().unwrap();
                let mut pending = tempfile::NamedTempFile::new_in(dir)?;
                pending.write_all(text.as_bytes())?;
                pending.persist_noclobber(dir.join(&file))?;
                Ok(json!({"file":file,"review":"Today → Import → Choose Routine File"}))
            }
            _ => bail!("Unavailable offline"),
        }
    }
}
