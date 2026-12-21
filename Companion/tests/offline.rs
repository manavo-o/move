mod support;
use serde_json::json;
use std::fs;
use support::Client;

#[test]
fn summaries_and_opt_in_drafts() {
    let home = tempfile::tempdir().unwrap();
    let path = home.path().join("summary.json");
    let rows: Vec<_> = (0..61)
        .map(|i| {
            let name = if i == 60 {
                "Squat".to_owned()
            } else {
                format!("Lift {i:02}")
            };
            json!({"exercise":name,"sets":4,"sessions":2,"bestKg":80,"bestReps":12})
        })
        .collect();
    fs::write(&path, serde_json::to_vec(&rows).unwrap()).unwrap();
    let file = path.to_str().unwrap();
    let mut client = Client::start(home.path(), &[file], 2);
    assert_eq!(
        client.call("training_totals", json!({})),
        json!({"sets":244,"exercises":61})
    );
    assert_eq!(
        client.call("search_exercises", json!({"query":"squ"}))["result"][0]["exercise"],
        "Squat"
    );
    for (offset, count) in [(0, 25), (25, 25), (50, 11)] {
        let result = client.call("search_exercises", json!({"offset":offset}));
        assert_eq!(result["result"].as_array().unwrap().len(), count);
    }
    client.rejects("search_exercises", json!({"offset":-1}));
    let lift = json!({"name":"Squat","sets":3,"reps":8,"kg":62.5});
    client.rejects("propose_routine", json!({"exercises":[lift]}));
    let mut drafts = Client::start(
        home.path(),
        &[file, "--drafts", home.path().to_str().unwrap()],
        3,
    );
    for target in ["8", "8-12"] {
        let mut item = lift.clone();
        if target == "8-12" {
            item["maxReps"] = json!(12)
        }
        let result = drafts.call("propose_routine", json!({"exercises":[item]}));
        let content =
            fs::read_to_string(home.path().join(result["file"].as_str().unwrap())).unwrap();
        assert_eq!(content, format!("Squat 3x{target} @ 62.500 kg\n"));
    }
    for (field, value) in [
        ("maxReps", json!(7)),
        ("name", json!("A\nB")),
        ("kg", json!(-1)),
    ] {
        let mut item = lift.clone();
        item[field] = value;
        drafts.rejects("propose_routine", json!({"exercises":[item]}));
    }
    for count in [0, 81] {
        drafts.rejects(
            "propose_routine",
            json!({"exercises":vec![lift.clone();count]}),
        );
    }
    assert_eq!(fs::read_dir(home.path()).unwrap().count(), 3);
}
