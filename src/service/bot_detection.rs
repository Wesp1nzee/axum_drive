use redis::aio::ConnectionManager;
use redis::AsyncCommands;
use regex::Regex;

use crate::models::contact::{ContactSubmission, BehaviorData};

pub struct BotDetectionService {
    pub redis_conn: ConnectionManager,
}

impl BotDetectionService {
    pub fn new(redis_conn: ConnectionManager) -> Self {
        Self { redis_conn }
    }

    pub async fn analyze_behavior(&mut self, behavior: &BehaviorData, client_ip: &str) -> Result<bool, Box<dyn std::error::Error>> {
        let mut suspicious_score = 0;

        if behavior.interaction_time < 3000 {
            suspicious_score += 3;
            tracing::warn!("Suspicious: Too fast interaction time: {}ms", behavior.interaction_time);
        }

        if behavior.mouse_movements < 5 {
            suspicious_score += 2;
            tracing::warn!("Suspicious: Low mouse movements: {}", behavior.mouse_movements);
        }

        if behavior.keystrokes < 10 {
            suspicious_score += 2;
            tracing::warn!("Suspicious: Low keystrokes: {}", behavior.keystrokes);
        }

        if behavior.behavior_score < 2.0 {
            suspicious_score += 2;
            tracing::warn!("Suspicious: Low behavior score: {}", behavior.behavior_score);
        }

        let fingerprint_key = format!("fingerprint:{}", behavior.fingerprint);
        let fingerprint_count: i32 = match self.redis_conn.incr(&fingerprint_key, 1).await {
            Ok(v) => v,
            Err(err) => {
                tracing::error!("Redis INCR fingerprint error: {}", err);
                1
            }
        };

        let _ : redis::RedisResult<bool> = self.redis_conn.expire(&fingerprint_key, 3600).await;

        if fingerprint_count > 5 {
            suspicious_score += 3;
            tracing::warn!("Suspicious: Repeated fingerprint usage: {} times", fingerprint_count);
        }

        let ip_key = format!("ip_submissions:{}", client_ip);
        let ip_count: i32 = match self.redis_conn.incr(&ip_key, 1).await {
            Ok(v) => v,
            Err(err) => {
                tracing::error!("Redis INCR ip_count error: {}", err);
                1
            }
        };

        let _ : redis::RedisResult<bool> = self.redis_conn.expire(&ip_key, 3600).await;

        if ip_count > 3 {
            suspicious_score += 2;
            tracing::warn!("Suspicious: Too many submissions from IP: {} times", ip_count);
        }

        if self.analyze_timing_pattern(behavior).await? {
            suspicious_score += 2;
            tracing::warn!("Suspicious: Unrealistic timing pattern detected");
        }

        Ok(suspicious_score >= 5)
    }

    async fn analyze_timing_pattern(&self, behavior: &BehaviorData) -> Result<bool, Box<dyn std::error::Error>> {
        if behavior.interaction_time > 0 && behavior.keystrokes > 0 {
            let typing_speed = (behavior.keystrokes as f64 / behavior.interaction_time as f64) * 1000.0;
            return Ok(typing_speed > 15.0);
        }
        Ok(false)
    }

    pub fn analyze_content_patterns(submission: &ContactSubmission) -> bool {
        let suspicious_patterns = [
            r"(?i)(viagra|cialis|casino|lottery|winner|congratulations)",
            r"(.)\1{4,}",
            r"(?i)(click here|limited time|act now|urgent|free money)",
        ];

        let text_to_check = format!("{} {} {}", submission.name, submission.message, submission.email);

        for pattern in &suspicious_patterns {
            if let Ok(regex) = Regex::new(pattern) {
                if regex.is_match(&text_to_check) {
                    tracing::warn!("Suspicious content pattern matched: {}", pattern);
                    return true;
                }
            }
        }

        false
    }

    pub fn validate_data_structure(submission: &ContactSubmission) -> Vec<String> {
        let mut errors = Vec::new();

        if submission.name.len() < 2 || submission.name.len() > 255 {
            errors.push("Имя должно содержать 2-255 символов".to_string());
        }

        if !Regex::new(r"^[a-zA-Zа-яА-ЯёЁ\s\-']{2,255}$").unwrap().is_match(&submission.name) {
            errors.push("Имя содержит недопустимые символы".to_string());
        }

        if !submission.email.contains('@') || submission.email.len() > 254 {
            errors.push("Некорректный email адрес".to_string());
        }

        if submission.message.len() < 10 || submission.message.len() > 1000 {
            errors.push("Сообщение должно содержать 10-1000 символов".to_string());
        }
        errors
    }
}