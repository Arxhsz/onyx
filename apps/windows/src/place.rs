//! Where this PC is, for the AI. Only while the switch in the settings is on. The server's side is phone/where.py.
use serde_json::{Value, json};
use std::{
    sync::atomic::{AtomicBool, Ordering::SeqCst},
    time::{SystemTime, UNIX_EPOCH},
};
use windows::Devices::Geolocation::{GeolocationAccessStatus, Geolocator, PositionAccuracy};

static ON: AtomicBool = AtomicBool::new(false);

/// What to tell the server: after connecting, and when the switch is used.
pub fn share(on: bool) -> Value {
    ON.store(on, SeqCst);
    json!({"op": "where", "id": format!("windows-{}", name()), "on": on, "name": name()})
}

fn name() -> String {
    std::env::var("COMPUTERNAME").unwrap_or_else(|_| "Windows PC".into())
}

/// True when the message was the question where this PC is. The answer takes a while and comes from its own thread.
pub fn handle(message: &Value, send: impl FnOnce(Value) + Send + 'static) -> bool {
    let Some(ask) = message["ask"].as_str().filter(|_| message["type"] == "locate") else { return false };
    let ask = ask.to_owned();
    std::thread::spawn(move || {
        if ON.load(SeqCst) {
            let mut answer = find().unwrap_or_else(|problem| json!({"problem": problem}));
            (answer["op"], answer["ask"]) = (json!("here"), json!(ask));
            if ON.load(SeqCst) {
                send(answer);
            }
        }
    });
    true
}

fn find() -> Result<Value, String> {
    let words = |e: windows::core::Error| format!("Windows found no position. Its own location switch may be off, in Windows Settings, Privacy & security, Location ({})", e.message());
    if Geolocator::RequestAccessAsync().and_then(|a| a.get()).map_err(words)? != GeolocationAccessStatus::Allowed {
        return Err("Windows does not let Onyx see the location. The user can allow it in Windows Settings, Privacy & security, Location".into());
    }
    let locator = Geolocator::new().map_err(words)?;
    locator.SetDesiredAccuracy(PositionAccuracy::High).map_err(words)?;
    let place = locator.GetGeopositionAsync().and_then(|p| p.get()).and_then(|p| p.Coordinate()).map_err(words)?;
    let at = place.Point().and_then(|p| p.Position()).map_err(words)?;
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0., |d| d.as_secs_f64());
    Ok(json!({"lat": at.Latitude, "lon": at.Longitude, "accuracy": place.Accuracy().unwrap_or(0.), "at": now}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{sync::mpsc, time::Duration};

    #[test]
    fn answers_only_while_shared() {
        let (send, got) = mpsc::channel();
        let ask = json!({"type": "locate", "ask": "w1"});
        assert_eq!(share(false)["on"], false);
        let first = send.clone();
        assert!(handle(&ask, move |v| drop(first.send(v))));
        assert!(got.recv_timeout(Duration::from_millis(400)).is_err(), "off means no answer");
        assert!(!handle(&json!({"type": "threads"}), |_| ()));
        share(true);
        assert!(handle(&ask, move |v| drop(send.send(v))));
        let answer = got.recv_timeout(Duration::from_secs(20)).unwrap();
        assert_eq!((&answer["op"], &answer["ask"]), (&json!("here"), &json!("w1")));
        assert!(answer["lat"].is_f64() || answer["problem"].is_string());
        println!("{}", if answer["lat"].is_f64() { "a position" } else { answer["problem"].as_str().unwrap() });
    }
}
