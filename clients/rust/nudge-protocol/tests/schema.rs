//! These hand-written types against `packages/protocol/schema/v1.json`, the TypeBox schemas
//! written out: every type, with every optional field set, must validate against its schema and
//! use exactly the keys the schema names, so a field renamed, added or dropped on either side
//! fails here.

use std::sync::LazyLock;

use nudge_protocol::*;
use serde::Serialize;
use serde_json::{Map, Value, json};

static SCHEMA: LazyLock<Value> = LazyLock::new(|| {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../packages/protocol/schema/v1.json"
    );
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
});

fn def(name: &str) -> &'static Value {
    SCHEMA["$defs"]
        .get(name)
        .unwrap_or_else(|| panic!("no {name} in schema/v1.json"))
}

/// `value` serialized validates against the schema `name`, has all of its keys and no others,
/// and reads back as itself.
fn check<T>(name: &str, value: &T)
where
    T: Serialize + serde::de::DeserializeOwned + PartialEq + std::fmt::Debug,
{
    let json = serde_json::to_value(value).unwrap();
    let schema = def(name);
    let validator = jsonschema::validator_for(schema).unwrap();
    let errors: Vec<String> = validator
        .iter_errors(&json)
        .map(|e| format!("{e} at {}", e.instance_path()))
        .collect();
    assert!(errors.is_empty(), "{name}: {json} is not valid: {errors:?}");
    same_keys(name, schema, &json);
    assert_eq!(
        &serde_json::from_value::<T>(json).unwrap(),
        value,
        "{name} reads back"
    );
}

/// Every object in `value` has exactly the keys its schema lists.
fn same_keys(at: &str, schema: &Value, value: &Value) {
    if let Some(variants) = schema.get("anyOf").and_then(Value::as_array) {
        let variant = variants
            .iter()
            .find(|variant| fits(variant, value))
            .unwrap_or_else(|| panic!("{at}: no variant for {value}"));
        return same_keys(at, variant, value);
    }
    match value {
        Value::Object(map) => {
            let Some(properties) = schema.get("properties").and_then(Value::as_object) else {
                return; // A record, such as a tool's args.
            };
            let mut ours: Vec<&String> = map.keys().collect();
            let mut theirs: Vec<&String> = properties.keys().collect();
            ours.sort();
            theirs.sort();
            assert_eq!(ours, theirs, "{at}: keys differ from the schema");
            for (key, child) in map {
                same_keys(&format!("{at}.{key}"), &properties[key], child);
            }
        }
        Value::Array(items) => {
            if let Some(item) = schema.get("items") {
                for (index, child) in items.iter().enumerate() {
                    same_keys(&format!("{at}[{index}]"), item, child);
                }
            }
        }
        _ => {}
    }
}

/// Whether `value` is the variant `schema`: valid, and for objects, with its constant keys.
fn fits(schema: &Value, value: &Value) -> bool {
    let constants = match (value, schema.get("properties").and_then(Value::as_object)) {
        (Value::Object(map), Some(properties)) => {
            properties
                .iter()
                .all(|(key, property)| match property.get("const") {
                    Some(constant) => map.get(key) == Some(constant),
                    None => true,
                })
        }
        _ => true,
    };
    constants && jsonschema::validator_for(schema).unwrap().is_valid(value)
}

fn ann() -> Player {
    Player {
        id: "ann".into(),
        display_name: "Ann".into(),
        address: Some("ann@home.example/robin".into()),
    }
}

fn room() -> Room {
    Room {
        id: "trip".into(),
        kind: RoomKind::Shared,
        name: "Trip".into(),
        members: vec![ann()],
        images_to_model: Some(true),
    }
}

fn tool() -> ToolPart {
    let mut args = Map::new();
    args.insert("task".into(), json!("look"));
    ToolPart {
        call_id: "c1".into(),
        name: "browse".into(),
        args,
        status: ToolStatus::Done,
        result: Some("ok".into()),
        is_error: Some(false),
        details: Some(json!({ "login": true })),
        output: Some("…".into()),
        truncated: Some(true),
        pressed: Some(Pressed {
            button: "go".into(),
            by: ann(),
        }),
    }
}

fn items() -> Vec<TimelineItem> {
    vec![
        TimelineItem::User(UserItem {
            id: "user:1".into(),
            text: "Hi".into(),
            author: Some(ann()),
            sent_at: Some(1.0),
            client_id: Some("client-1".into()),
            request_id: Some("r1".into()),
            private_to: Some(ann()),
            attachments: Some(vec![Attachment {
                id: "a1".into(),
                name: "photo.jpg".into(),
                mime: "image/jpeg".into(),
                size: 1024,
                kind: AttachmentKind::Image,
            }]),
            press: Some(Press {
                call_id: "c0".into(),
                button: "go".into(),
            }),
        }),
        TimelineItem::Nudge(NudgeItem {
            id: "nudge:2".into(),
            text: "Time".into(),
            fired_at: 2.0,
            private_to: Some(ann()),
        }),
        TimelineItem::Approval(ApprovalItem {
            id: "approval:3".into(),
            approval_id: "a1".into(),
            summary: "Pay".into(),
            status: ApprovalStatus::Denied,
            decided_by: Some("Ann".into()),
            private_to: Some(ann()),
        }),
        TimelineItem::Answer(AnswerItem {
            id: "answer:4".into(),
            status: AnswerStatus::Failed,
            error: Some("boom".into()),
            parts: vec![
                Part::Text { text: "a".into() },
                Part::Reasoning { text: "b".into() },
                Part::Tool(tool()),
            ],
            started_at: Some(1.0),
            prompted_by: Some(PromptedBy::Watch),
            private_to: Some(ann()),
        }),
        TimelineItem::Marker(MarkerItem {
            id: "marker:5".into(),
            kind: MarkerKind::Compacted,
        }),
    ]
}

fn room_view() -> RoomView {
    RoomView {
        room: room(),
        timeline: items(),
        has_earlier: true,
        live: Live {
            running: true,
            status: Some(Status::Retrying {
                attempt: 2,
                at: 3.0,
                error: "busy".into(),
            }),
        },
        queue: vec![QueuedMessage {
            id: 7,
            mode: QueueMode::FollowUp,
            text: "next".into(),
            author: Some(ann()),
            client_id: Some("client-1".into()),
            request_id: Some("r2".into()),
            nudge: false,
            private_to: Some(ann()),
            attachments: Some(vec![Attachment {
                id: "a2".into(),
                name: "notes.pdf".into(),
                mime: "application/pdf".into(),
                size: 2048,
                kind: AttachmentKind::File,
            }]),
        }],
        approvals: vec![Approval {
            id: "a1".into(),
            summary: "Pay".into(),
            status: ApprovalStatus::Done,
            requested_at: 1.0,
            decided_by: Some(ann()),
            decided_at: Some(2.0),
            result: Some("paid".into()),
            private_to: Some(ann()),
            admin_only: Some(true),
            inputs: vec![
                ApprovalInput {
                    name: "token".into(),
                    label: "GitHub token".into(),
                    secret: true,
                    description: Some("A fine-grained one".into()),
                    optional: Some(false),
                },
                ApprovalInput {
                    name: "note".into(),
                    label: "Note".into(),
                    secret: false,
                    description: Some("For the log".into()),
                    optional: Some(true),
                },
            ],
            client_action: Some(ClientAction::ExeNew {
                name: "proj-1".into(),
                image: Some("ubuntu:24.04".into()),
                ssh_key: Some("ssh-ed25519 AAAA nudge".into()),
            }),
            rule: Some(ApprovalRuleOffer {
                label: "payments".into(),
            }),
            auto: Some(true),
        }],
        memory: vec![Fact {
            id: "f1".into(),
            text: "Likes tea".into(),
            created_at: 1.0,
            by: Some(ann()),
            owner: Some(ann()),
            private_to: Some(ann()),
        }],
        nudges: vec![RoomNudge {
            id: "n1".into(),
            message: "Water".into(),
            fire_at: 5.0,
            every: Some(60_000.0),
            private_to: Some(ann()),
        }],
        sharing_location: Some(vec![ann()]),
    }
}

fn room_list_view() -> RoomListView {
    RoomListView {
        player: ann(),
        rooms: vec![RoomListEntry {
            room: room(),
            running: false,
            pending_approvals: 1,
            last_item_at: Some(4.0),
        }],
        nudges: vec![RoomListNudge {
            id: "n1".into(),
            room_id: "trip".into(),
            message: "Water".into(),
            fire_at: 5.0,
            every: Some(60_000.0),
            private_to: Some(ann()),
        }],
        appearance: Some(appearance()),
    }
}

fn appearance() -> Appearance {
    Appearance {
        body: ["#e8361c".into(), "#ffb238".into()],
        eyes: "#ffd36b".into(),
        sparks: "#ff7a45".into(),
        eye_shape: "round".into(),
        accessory: "crown".into(),
    }
}

#[test]
fn views_match_the_schema() {
    check("Player", &ann());
    check("Room", &room());
    check("Part", &Part::Tool(tool()));
    for item in items() {
        check("TimelineItem", &item);
    }
    for status in [
        Status::Compacting,
        Status::CompactionFailed { error: "x".into() },
    ] {
        check("Status", &status);
    }
    for kind in [RoomKind::Lobby, RoomKind::Personal] {
        check("RoomKind", &kind);
    }
    for status in [
        ApprovalStatus::Pending,
        ApprovalStatus::Approved,
        ApprovalStatus::Failed,
    ] {
        check("ApprovalStatus", &status);
    }
    check("RoomView", &room_view());
    check("RoomListView", &room_list_view());
}

#[test]
fn frames_match_the_schema() {
    let description = ClientDescription {
        name: "nudge-rust".into(),
        version: "0.0.0".into(),
        platform: "linux".into(),
    };
    for frame in [
        ClientFrame::Hello {
            protocol: PROTOCOL_VERSION,
            token: "t".into(),
            client: description,
        },
        ClientFrame::Subscribe {
            target: Target::RoomList,
        },
        ClientFrame::Unsubscribe {
            target: Target::Room("trip".into()),
        },
        ClientFrame::Ping,
    ] {
        check("ClientFrame", &frame);
    }
    let path = vec![PathKey::Key("timeline".into()), PathKey::Index(0)];
    for frame in [
        ServerFrame::Welcome(Welcome {
            protocol: 1,
            server: ServerInfo {
                version: "1".into(),
            },
            epoch: "e".into(),
            player: ann(),
            client_id: "client-1".into(),
            heartbeat_ms: 25_000,
        }),
        ServerFrame::Snapshot {
            target: Target::Room("trip".into()),
            seq: 0,
            view: serde_json::to_value(room_view()).unwrap(),
        },
        ServerFrame::Snapshot {
            target: Target::RoomList,
            seq: 0,
            view: serde_json::to_value(room_list_view()).unwrap(),
        },
        ServerFrame::Patch {
            target: Target::RoomList,
            seq: 1,
            ops: vec![
                Op::Set {
                    path: path.clone(),
                    value: json!(1),
                },
                Op::Del { path: path.clone() },
                Op::Append {
                    path: path.clone(),
                    text: "x".into(),
                },
                Op::Splice {
                    path,
                    index: 0,
                    remove: 1,
                    insert: vec![json!(2)],
                },
            ],
        },
        ServerFrame::Unsubscribed {
            target: Target::RoomList,
            reason: UnsubscribedReason::NotFound,
        },
        ServerFrame::Unsubscribed {
            target: Target::RoomList,
            reason: UnsubscribedReason::Removed,
        },
        ServerFrame::Pong,
        ServerFrame::Error {
            message: "no".into(),
        },
    ] {
        check("ServerFrame", &frame);
    }
}

#[test]
fn http_bodies_match_the_schema() {
    let client = ClientInfo {
        name: "ios".into(),
        platform: "ios".into(),
    };
    // A server that gives no code, or one this client doesn't know, still reads.
    assert_eq!(
        serde_json::from_value::<ErrorResponse>(json!({ "error": "x" })).unwrap(),
        ErrorResponse {
            error: "x".into(),
            code: None,
        }
    );
    check(
        "ErrorResponse",
        &ErrorResponse {
            error: "Too many requests; try again in 3 s".into(),
            code: Some(error_code::RATE_LIMITED.into()),
        },
    );
    check(
        "AssistantsResponse",
        &AssistantsResponse {
            assistants: vec![AssistantInfo {
                name: "robin".into(),
                display_name: "Robin".into(),
                appearance: Some(appearance()),
            }],
        },
    );
    check(
        "PairRequest",
        &PairRequest {
            code: "7K3Q-M9XD".into(),
            client: client.clone(),
        },
    );
    check(
        "PairResponse",
        &PairResponse {
            token: "t".into(),
            client_id: "c".into(),
            player: ann(),
        },
    );
    check(
        "MeResponse",
        &MeResponse {
            player: ann(),
            client_id: "c".into(),
            admin: true,
        },
    );
    check(
        "CreateRoomRequest",
        &CreateRoomRequest {
            name: "Trip".into(),
            members: Some(vec!["bo".into()]),
        },
    );
    check(
        "RenameRoomRequest",
        &RenameRoomRequest {
            name: "Trip".into(),
        },
    );
    check("RoomImagesRequest", &RoomImagesRequest { allowed: true });
    for when_busy in [WhenBusy::FollowUp, WhenBusy::Steer, WhenBusy::Reject] {
        check(
            "MessageRequest",
            &MessageRequest {
                text: "Hi".into(),
                request_id: "r1".into(),
                when_busy: Some(when_busy),
                private: Some(true),
                attachments: Some(vec!["a1".into()]),
            },
        );
    }
    check("MessageResponse", &MessageResponse { submission_id: 3 });
    check(
        "TimelineResponse",
        &TimelineResponse {
            items: items(),
            before: Some("cursor".into()),
        },
    );
    check("RememberRequest", &RememberRequest { text: "x".into() });
    check(
        "DecideRequest",
        &DecideRequest {
            approve: true,
            inputs: Some([("token".to_owned(), "s3cret".to_owned())].into()),
            always: true,
        },
    );
    check(
        "ApprovalRulesResponse",
        &ApprovalRulesResponse {
            rules: vec![ApprovalRule {
                key: "terminal/run/git".into(),
                label: "terminal commands that run git".into(),
                by: ann(),
                created_at: 1.0,
            }],
        },
    );
    check(
        "ClientAction",
        &ClientAction::ExeRm {
            name: "proj-1".into(),
        },
    );
    check(
        "ClientAction",
        &ClientAction::ExeNew {
            name: "proj-1".into(),
            image: Some("ubuntu:24.04".into()),
            ssh_key: Some("ssh-ed25519 AAAA nudge".into()),
        },
    );
    check(
        "PlayerMemoryResponse",
        &PlayerMemoryResponse {
            facts: vec![Fact {
                id: "p1".into(),
                text: "Likes tea".into(),
                created_at: 1.0,
                by: Some(ann()),
                owner: Some(ann()),
                private_to: Some(ann()),
            }],
            shared: true,
        },
    );
    check("ShareMemoryRequest", &ShareMemoryRequest { shared: false });
    let extension = RoomExtension {
        name: "browser".into(),
        version: Some("0.1.0".into()),
        description: Some("Browses the web".into()),
        enabled: false,
        by_default: true,
        error: Some("setup threw".into()),
    };
    check("RoomExtension", &extension);
    check(
        "RoomExtensionsResponse",
        &RoomExtensionsResponse {
            extensions: vec![extension],
        },
    );
    check(
        "SetRoomExtensionRequest",
        &SetRoomExtensionRequest {
            enabled: Some(true),
        },
    );
    check(
        "SetRoomExtensionRequest",
        &SetRoomExtensionRequest { enabled: None },
    );
    let settings = json!({ "maxMegabytes": 5 }).as_object().unwrap().clone();
    let setup = ExtensionSetup {
        from: "./extensions/documents".into(),
        name: Some("documents".into()),
        version: Some("0.1.0".into()),
        description: Some("Documents per room".into()),
        configured: true,
        enabled: true,
        rooms: Some(vec![RoomKind::Personal, RoomKind::Shared]),
        settings: settings.clone(),
        schema: Some(json!({ "type": "object", "properties": {} })),
        missing_env: vec!["MAIL_PASSWORD".into()],
        error: Some("Cannot find module".into()),
        failed: Some("setup threw".into()),
    };
    check("ExtensionSetup", &setup);
    check(
        "ExtensionSetupsResponse",
        &ExtensionSetupsResponse {
            extensions: vec![setup],
        },
    );
    check(
        "SaveExtensionSetupsRequest",
        &SaveExtensionSetupsRequest {
            extensions: vec![SavedExtensionSetup {
                from: "./extensions/documents".into(),
                enabled: false,
                settings: Some(settings),
                rooms: Some(vec![RoomKind::Lobby]),
            }],
        },
    );
    check(
        "ProtectRequest",
        &ProtectRequest {
            value: "Ann".into(),
            kind: Some("NAME".into()),
            private: Some(true),
        },
    );
    check(
        "PrivateValuesResponse",
        &PrivateValuesResponse {
            values: vec![PrivateValue {
                placeholder: "⟦PRIVATE1⟧".into(),
                kind: "PRIVATE".into(),
                value: "Storgata 5".into(),
            }],
        },
    );
    check(
        "ProtectResponse",
        &ProtectResponse {
            placeholder: "⟦NAME1⟧".into(),
        },
    );
    check(
        "CreatePlayerRequest",
        &CreatePlayerRequest {
            display_name: "Bo".into(),
        },
    );
    check("PlayerResponse", &PlayerResponse { player: ann() });
    check(
        "PairingCodeRequest",
        &PairingCodeRequest {
            player_id: "bo".into(),
        },
    );
    check(
        "PairingCodeResponse",
        &PairingCodeResponse {
            code: "7K3Q-M9XD".into(),
            link: "nudge://pair".into(),
            expires_at: 1.0,
        },
    );
    check(
        "RoomsResponse",
        &RoomsResponse {
            rooms: vec![room()],
        },
    );
    check(
        "TokensResponse",
        &TokensResponse {
            tokens: vec![TokenInfo {
                client_id: "c".into(),
                player_id: "ann".into(),
                created_at: 1.0,
                client: Some(client),
                last_used_at: Some(2.0),
                expires_at: Some(3.0),
            }],
        },
    );
    for (platform, environment) in [
        (DevicePlatform::Apns, Some(PushEnvironment::Sandbox)),
        (DevicePlatform::Apns, Some(PushEnvironment::Production)),
    ] {
        check(
            "DeviceRequest",
            &DeviceRequest::Native(NativeDevice {
                platform,
                token: "ab12".into(),
                environment,
                account: Some("a".into()),
            }),
        );
    }
    check(
        "DeviceRequest",
        &DeviceRequest::Native(NativeDevice {
            platform: DevicePlatform::Fcm,
            token: "x".into(),
            environment: Some(PushEnvironment::Production),
            account: Some("Ab_-12".into()),
        }),
    );
    check(
        "DeviceRequest",
        &DeviceRequest::Relay(RelayDevice {
            platform: RelayPlatform::Relay,
            relay: "https://relay.example".into(),
            handle: "h1.abc".into(),
            device_key: "A".repeat(43),
            account: Some("x".repeat(22)),
        }),
    );
    check(
        "DevicesResponse",
        &DevicesResponse {
            apns: true,
            fcm: false,
            relays: vec!["https://relay.example".into()],
        },
    );
    let profile = Profile {
        display_name: "Ann".into(),
        avatar: Some("data:image/png;base64,AA==".into()),
        time_zone: Some("Europe/Oslo".into()),
        language: Some("nb".into()),
        notifications: Some(NotificationPrefs {
            answers: Some(true),
            approvals: Some(false),
        }),
        extensions: Some([("hello".to_owned(), json_map(json!({ "greeting": "Hei" })))].into()),
    };
    check("Profile", &profile);
    check(
        "UpdateProfileRequest",
        &UpdateProfileRequest {
            display_name: Some("Ann".into()),
            avatar: Some(None),
            time_zone: Some(Some("Europe/Oslo".into())),
            language: Some(None),
            notifications: Some(Some(NotificationPrefs {
                answers: Some(false),
                approvals: Some(true),
            })),
            extensions: Some(Some(
                [
                    (
                        "hello".to_owned(),
                        Some(json_map(json!({ "greeting": "Hei" }))),
                    ),
                    ("mail".to_owned(), None),
                ]
                .into(),
            )),
        },
    );
    // Left out, `null` and set read back apart.
    assert_eq!(
        serde_json::to_value(UpdateProfileRequest {
            avatar: Some(None),
            ..Default::default()
        })
        .unwrap(),
        json!({ "avatar": null })
    );
    check(
        "PersonalDetails",
        &PersonalDetails {
            full_name: Some("Ann Berg".into()),
            email: Some("ann@example.com".into()),
            phone: Some("+47 912 34 567".into()),
            address: Some("Storgata 5B, 0151 Oslo".into()),
            location: Some(KnownLocation {
                text: "Oslo S (59.9139, 10.7522)".into(),
                at: 1_700_000_000_000.0,
            }),
            location_rooms: Some(vec!["trip".into()]),
        },
    );
    check(
        "ShareLocationRequest",
        &ShareLocationRequest { shared: true },
    );
    check(
        "UpdatePersonalRequest",
        &UpdatePersonalRequest {
            full_name: Some(Some("Ann Berg".into())),
            email: Some(None),
            phone: Some(Some("+47 912 34 567".into())),
            address: Some(None),
            location: Some(Some(LocationRequest {
                latitude: 59.9139,
                longitude: 10.7522,
                place: Some("Oslo S".into()),
            })),
        },
    );
    assert_eq!(
        serde_json::to_value(UpdatePersonalRequest {
            location: Some(None),
            ..Default::default()
        })
        .unwrap(),
        json!({ "location": null })
    );
    let settings = PlayerSettingsSchema {
        name: "hello".into(),
        version: Some("1.0.0".into()),
        description: Some("Says hello".into()),
        schema: json!({ "type": "object" }),
    };
    check("PlayerSettingsSchema", &settings);
    check(
        "PlayerSettingsResponse",
        &PlayerSettingsResponse {
            extensions: vec![settings],
        },
    );
    let place = PlaceRequest {
        server: "https://away.example".into(),
        assistant: "team".into(),
    };
    check("PlaceRequest", &place);
    let membership = Membership {
        server: place.server.clone(),
        assistant: place.assistant.clone(),
        since: 1.0,
        carry_memory: true,
    };
    check("Membership", &membership);
    check(
        "MembershipsResponse",
        &MembershipsResponse {
            address: "vegard@home.example/robin".into(),
            memberships: vec![membership],
        },
    );
    check(
        "CarryMemoryRequest",
        &CarryMemoryRequest {
            server: place.server.clone(),
            assistant: place.assistant.clone(),
            carry: false,
        },
    );
    let sealed = Sealed {
        v: 1,
        epk: "e".into(),
        iv: "i".into(),
        data: "d".into(),
        tag: "t".into(),
    };
    check("Sealed", &sealed);
    check(
        "AssertResponse",
        &AssertResponse {
            assertion: sealed.clone(),
        },
    );
    check(
        "OwnedServersResponse",
        &OwnedServersResponse {
            servers: vec![OwnedServer {
                server: "https://robin.exe.xyz".into(),
                since: 1.0,
            }],
        },
    );
    check(
        "ServerRequest",
        &ServerRequest {
            server: "https://robin.exe.xyz".into(),
        },
    );
    check("JoinRequest", &JoinRequest { assertion: sealed });
    check(
        "InviteRequest",
        &InviteRequest {
            address: "vegard@home.example/robin".into(),
        },
    );
    let invite = Invite {
        id: "i1".into(),
        address: "vegard@home.example/robin".into(),
        by: "ann".into(),
        created_at: 1.0,
        expires_at: 2.0,
    };
    check("Invite", &invite);
    check(
        "InviteResponse",
        &InviteResponse {
            invite: invite.clone(),
            link: "nudge://join?server=https%3A%2F%2Faway.example&assistant=team".into(),
        },
    );
    check(
        "InvitesResponse",
        &InvitesResponse {
            invites: vec![invite],
        },
    );
    let roles = [
        ModelRole::System,
        ModelRole::User,
        ModelRole::Assistant,
        ModelRole::ToolResult,
    ];
    check(
        "ModelViewResponse",
        &ModelViewResponse {
            messages: roles
                .into_iter()
                .map(|role| ModelMessage {
                    role,
                    text: "⟦NAME1⟧".into(),
                })
                .collect(),
        },
    );
    let month = MonthUsage {
        month: "2026-10".into(),
        total: 1.5,
        players: [("ann".to_owned(), 1.0)].into(),
        rooms: [("trip".to_owned(), 1.5)].into(),
    };
    check("MonthUsage", &month);
    check(
        "UsageResponse",
        &UsageResponse {
            month: "2026-10".into(),
            total: 1.5,
            mine: 1.0,
            budget: UsageBudget {
                monthly_usd: Some(20.0),
                per_player_usd: Some(5.0),
            },
            months: Some(vec![month]),
        },
    );
}

#[test]
fn server_and_setup_bodies_match_the_schema() {
    let client = ClientInfo {
        name: "android".into(),
        platform: "android".into(),
    };
    let model = ModelChoice {
        provider: "anthropic".into(),
        model_id: "claude-sonnet-5".into(),
    };
    let budget = AssistantBudget {
        monthly_usd: Some(20.0),
        per_player_usd: Some(5.0),
        warn_at: Some(0.8),
        warn_usd: Some(40.0),
    };
    let assistant = ServerAssistant {
        name: "robin".into(),
        display_name: "Robin".into(),
        model: model.clone(),
        time_zone: Some("Europe/Oslo".into()),
        instructions: Some("Be brief.".into()),
        style: Some(AssistantStyle::Concise),
        autonomy: Some(AssistantAutonomy::Independent),
        budget: Some(budget.clone()),
        running: true,
    };
    let owner = ServerOwner {
        id: "o1".into(),
        assistant: Some("robin".into()),
        player_id: Some("ann".into()),
        address: Some("ann@home.example/robin".into()),
        added_at: 1.0,
    };
    check(
        "AdminPlayer",
        &AdminPlayer {
            id: "bo".into(),
            display_name: "Bo".into(),
            admin: true,
        },
    );
    check("SetAdminRequest", &SetAdminRequest { admin: true });
    check(
        "SetAppearanceRequest",
        &SetAppearanceRequest {
            appearance: Some(appearance()),
        },
    );
    check(
        "SetAppearanceRequest",
        &SetAppearanceRequest { appearance: None },
    );
    check(
        "AppearanceResponse",
        &AppearanceResponse {
            appearance: Some(appearance()),
        },
    );
    check("ModelChoice", &model);
    check("AssistantBudget", &budget);
    check("ServerAssistant", &assistant);
    check(
        "ServerAssistantsResponse",
        &ServerAssistantsResponse {
            assistants: vec![assistant.clone()],
        },
    );
    check(
        "CreateAssistantRequest",
        &CreateAssistantRequest {
            name: "kari".into(),
            display_name: Some("Kari".into()),
            model: Some(model.clone()),
            time_zone: Some("Europe/Oslo".into()),
            instructions: Some("x".into()),
            style: Some(AssistantStyle::Detailed),
            autonomy: Some(AssistantAutonomy::Cautious),
            budget: Some(budget.clone()),
            first_player: Some(FirstPlayer {
                display_name: "Kari".into(),
            }),
            invite: Some("ann@home.example/robin".into()),
        },
    );
    check(
        "CreateAssistantResponse",
        &CreateAssistantResponse {
            assistant: assistant.clone(),
            pairing: Some(FirstPlayerPairing {
                code: "7K3Q-M9XD".into(),
                link: "nudge://pair".into(),
                expires_at: 1.0,
                player_id: "kari".into(),
            }),
            join_link: Some("nudge://join".into()),
        },
    );
    check(
        "UpdateAssistantRequest",
        &UpdateAssistantRequest {
            display_name: Some(Some("Robin".into())),
            model: Some(Some(model.clone())),
            time_zone: Some(None),
            instructions: Some(Some("x".into())),
            style: Some(Some(AssistantStyle::Balanced)),
            autonomy: Some(None),
            budget: Some(Some(budget.clone())),
        },
    );
    check(
        "DeleteAssistantResponse",
        &DeleteAssistantResponse {
            backup: "nudge-1.nudgebackup".into(),
        },
    );
    let key = ProviderKey {
        provider: "anthropic".into(),
        source: KeySource::Env,
        variables: Some(vec!["ANTHROPIC_API_KEY".into()]),
    };
    check("ProviderKey", &key);
    let provider = ServerModelProvider {
        id: "opencode-go".into(),
        name: "OpenCode Go".into(),
        models: vec![ServerModel {
            id: "kimi-k3".into(),
            name: "Kimi K3".into(),
        }],
        key: key.clone(),
    };
    check("ServerModel", &provider.models[0]);
    check("ServerModelProvider", &provider);
    check(
        "ServerModelsResponse",
        &ServerModelsResponse {
            providers: vec![provider],
        },
    );
    check(
        "ProviderKeysResponse",
        &ProviderKeysResponse { keys: vec![key] },
    );
    check(
        "SetProviderKeyRequest",
        &SetProviderKeyRequest {
            key: "sk".into(),
            assistant: Some("robin".into()),
            test: Some(false),
        },
    );
    check("ServerOwner", &owner);
    check(
        "ServerOwnersResponse",
        &ServerOwnersResponse {
            owners: vec![owner.clone()],
        },
    );
    check(
        "AddOwnerRequest",
        &AddOwnerRequest {
            assistant: Some("robin".into()),
            player_id: Some("bo".into()),
            admin: Some(true),
            address: Some("ann@home.example/robin".into()),
        },
    );
    check(
        "InviteToAssistantRequest",
        &InviteToAssistantRequest {
            address: "ann@home.example/robin".into(),
        },
    );
    check(
        "InviteToAssistantResponse",
        &InviteToAssistantResponse {
            join_link: "nudge://join?server=x&assistant=work".into(),
        },
    );
    check(
        "ServerSessionRequest",
        &ServerSessionRequest {
            assistant: Some("robin".into()),
            client: client.clone(),
            assertion: Some(Sealed {
                v: 1,
                epk: "e".into(),
                iv: "i".into(),
                data: "d".into(),
                tag: "t".into(),
            }),
        },
    );
    check(
        "ServerKeyResponse",
        &ServerKeyResponse {
            signing_key: "s".into(),
            encryption_key: "e".into(),
        },
    );
    check(
        "ServerSessionResponse",
        &ServerSessionResponse {
            token: "nudge_server_x".into(),
            client_id: "c".into(),
            owner: owner.clone(),
        },
    );
    let updates = UpdateState {
        current: "0.1.0".into(),
        automatic: true,
        available: Some("0.2.0".into()),
        checked_at: Some(1.0),
        error: Some("x".into()),
    };
    check("UpdateState", &updates);
    check("SetUpdatesRequest", &SetUpdatesRequest { automatic: false });
    check(
        "GeoStatus",
        &GeoStatus {
            state: GeoState::Working,
            follow: true,
            limit_gb: 20.0,
            used_bytes: 1.0,
            regions: vec![GeoRegionStatus {
                id: "us/california".into(),
                name: "California".into(),
                by: GeoRegionBy::Follow,
                state: GeoRegionState::Downloading,
                step: Some("roads of California".into()),
                progress: Some(0.5),
                bytes: Some(1.0),
                updated_at: Some(1.0),
                used_at: Some(1.0),
                error: Some("x".into()),
            }],
            error: Some("x".into()),
        },
    );
    check(
        "SetGeoRequest",
        &SetGeoRequest {
            regions: Some(vec!["norway".into()]),
            follow: Some(false),
            limit_gb: Some(10.0),
        },
    );
    check(
        "GeoRegionsResponse",
        &GeoRegionsResponse {
            regions: vec![GeoRegion {
                id: "us/california".into(),
                name: "California".into(),
                parent: Some("north-america".into()),
            }],
        },
    );
    check(
        "ArrivalRegionsResponse",
        &ArrivalRegionsResponse {
            version: 3.0,
            regions: vec![ArrivalRegion {
                id: "p:home".into(),
                latitude: 59.9,
                longitude: 10.7,
                radius: 150.0,
            }],
            refresh: Some(RefreshCircle {
                latitude: 59.9,
                longitude: 10.7,
                radius: 2000.0,
            }),
        },
    );
    check(
        "RegionEventRequest",
        &RegionEventRequest {
            region_id: "k:N1".into(),
            event: RegionEvent::Exit,
        },
    );
    check("RegionEventResponse", &RegionEventResponse { fired: 1.0 });
    check(
        "PlacesResponse",
        &PlacesResponse {
            places: vec![SavedPlace {
                name: "home".into(),
                placeholder: "⟦PLACE:home⟧".into(),
                address: "Storgata 5".into(),
                radius: 150.0,
            }],
            reminders: vec![ArrivalReminder {
                id: "a1".into(),
                room_id: "trip".into(),
                on: ArrivalOn::Arrive,
                repeat: ArrivalRepeat::Once,
                // One or the other, but every key is checked.
                place: Some("home".into()),
                kind: Some("grocery store".into()),
                message: "Water the plants".into(),
            }],
        },
    );
    check(
        "WiredState",
        &WiredState {
            state: WiredStatus::Root,
            name: Some("home".into()),
            members: Some(vec![WiredMember {
                name: "robin".into(),
                anchor: false,
                device: Some(true),
            }]),
            relays: Some(vec!["https://robin.exe.xyz".into()]),
            relay: Some("https://home.example.com".into()),
            error: Some("x".into()),
        },
    );
    check(
        "WiredEnableRequest",
        &WiredEnableRequest {
            name: Some("box".into()),
        },
    );
    check(
        "WiredRelayRequest",
        &WiredRelayRequest {
            url: "https://robin.exe.xyz".into(),
        },
    );
    check(
        "WiredJoinRequest",
        &WiredJoinRequest {
            invite: "wired1abc".into(),
            relay_url: Some("https://robin.exe.xyz".into()),
            name: Some("robin".into()),
        },
    );
    check(
        "WiredRelayResponse",
        &WiredRelayResponse {
            invite: "wired1abc".into(),
        },
    );
    check(
        "WiredDeviceRequest",
        &WiredDeviceRequest {
            name: "Ann's iPhone".into(),
        },
    );
    check(
        "WiredDeviceResponse",
        &WiredDeviceResponse {
            invite: "wired1abc".into(),
            name: "ann-s-iphone-3f2a1c".into(),
            server: "box".into(),
        },
    );
    check(
        "ServerInfoResponse",
        &ServerInfoResponse {
            version: "0.1.0".into(),
            owner: owner.clone(),
            assistants: vec![assistant],
            updates: Some(updates),
            errors: Some(vec![ModelErrorShown {
                at: 1.0,
                assistant: Some("robin".into()),
                provider: "anthropic".into(),
                model: "claude".into(),
                message: "overloaded".into(),
            }]),
        },
    );
    check(
        "RecoveryKitRequest",
        &RecoveryKitRequest {
            passphrase: "correct horse".into(),
        },
    );
    check(
        "RecoveryKitResponse",
        &RecoveryKitResponse { kit: "{}".into() },
    );
    let s3 = BackupRemoteTarget::S3(S3Target {
        endpoint: "https://s3.eu-north-1.amazonaws.com".into(),
        bucket: "vault".into(),
        region: Some("eu-north-1".into()),
        prefix: Some("nudge/".into()),
        path_style: Some(false),
    });
    check(
        "BackupState",
        &BackupState {
            on: true,
            dir: Some("/data/backups".into()),
            every_hours: 24.0,
            keep: 14.0,
            last_backup_at: Some(1.0),
            remote: Some(s3.clone()),
            credentials: Some(BackupCredentials {
                user: "AKID".into(),
                from: CredentialsFrom::Server,
            }),
            last_upload_at: Some(2.0),
            last_error: Some("PUT /vault/: 403".into()),
            last_error_at: Some(3.0),
        },
    );
    check(
        "SetBackupRemoteRequest",
        &SetBackupRemoteRequest {
            target: s3,
            user: Some("AKID".into()),
            secret: Some("shh".into()),
            test: Some(true),
        },
    );
    check(
        "SetBackupRemoteRequest",
        &SetBackupRemoteRequest {
            target: BackupRemoteTarget::Webdav(WebDavTarget {
                url: "https://dav.example/".into(),
            }),
            user: Some("me".into()),
            secret: Some("app password".into()),
            test: Some(false),
        },
    );
    check(
        "BackupNowResponse",
        &BackupNowResponse {
            file: "nudge-20261024T100000Z.nudgebackup".into(),
            upload_error: Some("Upload to s3://vault/ failed".into()),
        },
    );

    check(
        "SetupInfoResponse",
        &SetupInfoResponse {
            open: true,
            providers: vec![SetupProvider {
                id: "anthropic".into(),
                name: "Anthropic".into(),
                models: vec![SetupModel {
                    id: "claude-sonnet-5".into(),
                    name: "Claude Sonnet 5".into(),
                }],
                recommended: "claude-sonnet-5".into(),
            }],
            local: vec![SetupLocalServer {
                id: "ollama".into(),
                name: "Ollama".into(),
                base_url: "http://127.0.0.1:11434/v1".into(),
                models: vec!["qwen3".into()],
            }],
        },
    );
    check(
        "SetupCodeRequest",
        &SetupCodeRequest {
            code: "ABCD-EFGH-JKMN".into(),
        },
    );
    check(
        "SetupKeyRequest",
        &SetupKeyRequest {
            code: "ABCD-EFGH-JKMN".into(),
            provider: "anthropic".into(),
            key: "sk".into(),
        },
    );
    check(
        "SetupRequest",
        &SetupRequest {
            code: "ABCD-EFGH-JKMN".into(),
            client,
            assistant: SetupAssistant {
                name: "robin".into(),
                display_name: Some("Robin".into()),
            },
            model,
            key: Some("sk".into()),
            local: Some("ollama".into()),
            you: SetupPerson {
                display_name: "Ann".into(),
            },
            public_url: Some("https://robin.exe.xyz".into()),
            backups: Some(true),
            federation: Some(true),
            home: Some(Sealed {
                v: 1,
                epk: "e".into(),
                iv: "i".into(),
                data: "d".into(),
                tag: "t".into(),
            }),
        },
    );
    check(
        "SetupResponse",
        &SetupResponse {
            assistant: "robin".into(),
            player: ann(),
            token: "nudge_x".into(),
            client_id: "c".into(),
            server_token: "nudge_server_x".into(),
            owner,
        },
    );
}

#[test]
fn reads_what_it_does_not_know() {
    // New keys are ignored; new kinds of part, item, status and frame read as `Unknown`.
    let item: TimelineItem =
        serde_json::from_value(json!({ "type": "poll", "id": "p:1" })).unwrap();
    assert_eq!(item, TimelineItem::Unknown);
    let part: Part = serde_json::from_value(json!({ "type": "image", "url": "x" })).unwrap();
    assert_eq!(part, Part::Unknown);
    let status: Status = serde_json::from_value(json!({ "kind": "thinking" })).unwrap();
    assert_eq!(status, Status::Unknown);
    let frame: ServerFrame =
        serde_json::from_value(json!({ "type": "resume", "from": 3 })).unwrap();
    assert_eq!(frame, ServerFrame::Unknown);
    let player: Player =
        serde_json::from_value(json!({ "id": "a", "displayName": "A", "avatar": "x" })).unwrap();
    assert_eq!(
        player,
        Player {
            address: None,
            ..ann_like("a", "A")
        }
    );
    assert_eq!(Target::parse("room:"), None);
    assert_eq!(Target::parse("home"), None);
    assert_eq!(Target::parse("room:a:b"), Some(Target::Room("a:b".into())));
}

fn ann_like(id: &str, name: &str) -> Player {
    Player {
        id: id.into(),
        display_name: name.into(),
        address: Some(format!("{id}@home.example/robin")),
    }
}

fn json_map(value: Value) -> Map<String, Value> {
    match value {
        Value::Object(map) => map,
        _ => panic!("not an object"),
    }
}

/// An approval with a client action this client doesn't know, or inputs it can't read, still
/// reads: the action is `None` and the unreadable inputs are left out, so it can be denied.
#[test]
fn reads_unknown_client_actions_and_inputs_leniently() {
    let approval: Approval = serde_json::from_value(json!({
        "id": "a1",
        "summary": "Do it",
        "status": "pending",
        "requestedAt": 1,
        "inputs": [
            { "name": "token", "label": "Token", "secret": true, "extra": 1 },
            { "label": "No name" }
        ],
        "clientAction": { "type": "fly.new", "name": "x" }
    }))
    .unwrap();
    assert_eq!(approval.client_action, None);
    assert_eq!(approval.inputs.len(), 1);
    assert_eq!(approval.inputs[0].name, "token");
    let broken: Approval = serde_json::from_value(json!({
        "id": "a1",
        "summary": "Do it",
        "status": "pending",
        "requestedAt": 1,
        "inputs": "nope",
        "clientAction": { "type": "exe.new" }
    }))
    .unwrap();
    assert_eq!((broken.inputs.len(), broken.client_action), (0, None));
    let plain: Approval = serde_json::from_value(json!({
        "id": "a1", "summary": "Do it", "status": "pending", "requestedAt": 1
    }))
    .unwrap();
    assert!(plain.inputs.is_empty() && plain.client_action.is_none());
    assert_eq!(
        serde_json::from_value::<ClientAction>(
            json!({ "type": "exe.new", "name": "p", "sshKey": "k" })
        )
        .unwrap(),
        ClientAction::ExeNew {
            name: "p".into(),
            image: None,
            ssh_key: Some("k".into())
        }
    );
}
