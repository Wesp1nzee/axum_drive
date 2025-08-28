use serde::{Deserialize, Serialize};

#[derive(Debug, Serialize)]
pub struct SuccessResponse {
    pub message: String,
    pub submission_id: String,
}

#[derive(Debug, Deserialize, Clone)]
pub struct BehaviorData {
    pub interaction_time: u64,
    pub mouse_movements: u32,
    pub keystrokes: u32,
    pub behavior_score: f64,
    pub fingerprint: String,
}

#[derive(Debug, Serialize)]
pub struct ErrorResponse {
    pub message: String,
    pub code: String,
}

#[derive(Debug, Deserialize, Clone)]
pub struct ContactSubmission {
    pub name: String,
    pub email: String,
    pub phone: Option<String>,
    pub message: String,
    pub privacy_agreement: bool,
    pub csrf_token: String,
    pub behavior_data: Option<BehaviorData>,
}
