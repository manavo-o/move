use rmcp::model::{Tool, ToolAnnotations};
use serde_json::{Value, json};

pub struct Operation {
    pub tool: Tool,
    pub validator: jsonschema::Validator,
    pub read: bool,
}

fn object(properties: Value, required: &[&str]) -> Value {
    json!({"type":"object","properties":properties,"required":required,"additionalProperties":false})
}

fn exercises(history: bool, draft: bool) -> Value {
    let reps = json!({"type":"integer","minimum":1,"maximum":9999});
    let mut fields = json!({"sets":{"type":"integer","minimum":1,"maximum":50,"default":1},"reps":reps,"kg":{"type":"number","minimum":0,"maximum":100000}});
    if !history {
        fields["maxReps"] = reps;
    }
    let group = object(fields.clone(), &["kg", "reps"]);
    fields["name"] = name();
    let mut lift = object(fields, &["name", "kg", "reps"]);
    if !draft {
        lift["properties"]["entries"] = json!({"type":"array","minItems":1,"maxItems":50,"items":group,"description":"Ordered set groups with different weights or reps. Omit top-level sets, reps, kg and maxReps when using entries."});
        lift["required"] = json!(["name"]);
        lift["oneOf"] = json!([{"required":["kg","reps"]},{"required":["entries"]}]);
    }
    json!({"type":"array","minItems":1,"maxItems":80,"items":lift})
}

fn name() -> Value {
    json!({"type":"string","minLength":1,"maxLength":120,"pattern":r"^[^\p{C}\p{Zl}\p{Zp}]+$"})
}

pub fn operations(live: bool, drafts: bool) -> Vec<Operation> {
    let mut ops = Vec::new();
    let mut add = |method: &'static str, description: &'static str, schema: Value, read: bool| {
        let annotations = ToolAnnotations::new()
            .read_only(read)
            .destructive(method.starts_with("update_") || method.starts_with("delete_"))
            .open_world(false);
        let tool = Tool::new(method, description, schema.as_object().unwrap().clone())
            .with_annotations(annotations);
        let validator = jsonschema::options()
            .should_validate_formats(true)
            .build(&schema)
            .expect("Invalid tool schema");
        ops.push(Operation {
            tool,
            validator,
            read,
        });
    };
    let query = json!({"type":"string"});
    let offset = json!({"type":"integer","minimum":0,"maximum":2147483647});
    let mut search = json!({"query":query,"offset":offset});
    if live {
        search["after"] =
            json!({"type":"string","description":"Last exercise name, overrides offset"});
    }
    add(
        "training_totals",
        "Count distinct exercises and completed sets.",
        object(json!({}), &[]),
        true,
    );
    add(
        "search_exercises",
        "Find exercise summaries and best lifts in kg, 25 per page.",
        object(search, &[]),
        true,
    );
    if drafts {
        add(
            "propose_routine",
            "Write a text draft for manual import. Use kg and seconds for planks.",
            object(json!({"exercises":exercises(false,true)}), &["exercises"]),
            false,
        );
    }
    if !live {
        return ops;
    }
    let id = json!({"type":"string","format":"uuid"});
    let date = json!({"type":"string","format":"date-time"});
    add(
        "latest_workout",
        "Read the newest completed workout in full, optionally matching a workout or exercise.",
        object(json!({"query":query}), &[]),
        true,
    );
    add(
        "exercise_progress",
        "Read chart points for an exact history exercise name. Session maxima, sampled for long histories. Plank reps are seconds.",
        object(
            json!({"name":name(),"metric":{"type":"string","enum":["kg","reps"]},"since":date}),
            &["name", "metric"],
        ),
        true,
    );
    let by_id = object(json!({"id":id}), &["id"]);
    add(
        "get_plan",
        "Read schedule, weekly goal, rest seconds, display unit, current active workout, phone time zone and write access.",
        object(json!({}), &[]),
        true,
    );
    let mut plan = object(
        json!({"schedule":{"type":"object","propertyNames":{"pattern":"^[1-7]$"},"additionalProperties":id},"goal":{"type":"integer","minimum":1,"maximum":14},"rest":{"type":"integer","enum":[0,30,45,60,90,120,180,240,300]},"unit":{"type":"string","enum":["kg","lb"]}}),
        &[],
    );
    plan["minProperties"] = json!(1);
    add(
        "update_plan",
        "Change supplied settings only. schedule replaces the full week using keys 1 (Sunday) to 7 (Saturday) and routine IDs. Empty schedule clears it.",
        plan,
        false,
    );
    add(
        "search_catalog",
        "Search exercise names and aliases, 25 per page.",
        object(json!({"query":query,"offset":offset}), &[]),
        true,
    );
    add(
        "list_routines",
        "List saved routines, 25 per page.",
        object(json!({"offset":offset}), &[]),
        true,
    );
    add(
        "list_workouts",
        "Search history by workout or exercise, newest first. Pass the last ID as after for the next 40.",
        object(json!({"query":query,"after":id}), &[]),
        true,
    );
    add(
        "get_workout",
        "Get a workout or routine by ID. Weight is kg. Plank reps are seconds.",
        by_id.clone(),
        true,
    );
    for (history, create, update, delete) in [
        (true, "create_workout", "update_workout", "delete_workout"),
        (false, "create_routine", "update_routine", "delete_routine"),
    ] {
        let mut fields = json!({"name":name(),"exercises":exercises(history,false)});
        let mut required = vec!["name", "exercises"];
        if history {
            fields["started"] = date.clone();
            fields["ended"] = date.clone();
            required.extend(["started", "ended"]);
        }
        add(
            create,
            if history {
                "Log a completed workout with actual reps, kg and ISO times with offsets."
            } else {
                "Save a uniquely named routine. Use kg and optional maxReps for ranges."
            },
            object(fields.clone(), &required),
            false,
        );
        fields["id"] = id.clone();
        let mut patch = object(fields, &["id"]);
        patch["minProperties"] = json!(2);
        add(
            update,
            "Update only supplied fields by ID. exercises replaces all exercises and sets. Use kg and seconds for planks.",
            patch,
            false,
        );
        add(
            delete,
            if history {
                "Permanently delete one completed workout by ID."
            } else {
                "Delete one routine and remove it from the schedule. Keeps history."
            },
            by_id.clone(),
            false,
        );
    }
    ops
}
