use axum::{
    http::StatusCode,
    response::IntoResponse,
    extract::State,
    Json,
};
use uuid::Uuid;
use redis::aio::ConnectionManager;
use axum_client_ip::ClientIp;
use std::net::IpAddr;
use tower_cookies::Cookies;

use crate::csrf::{CsrfService, CsrfTokenResponse};
use crate::state::AppState;
use crate::database::postgres::models::CreateSubmissionRequest;
use crate::models::contact::{
    ContactSubmission, 
    ErrorResponse, 
    SuccessResponse
};
use crate::service::bot_detection::BotDetectionService;

/// PATH:/api/v1/csrf-token
pub async fn get_csrf_token(
    State(state): State<AppState>,
    jar: Cookies,
) -> impl IntoResponse {
    let redis_conn: ConnectionManager = match state.db_redis.get_connection().await {
        Ok(conn) => conn,
        Err(err) => {
            tracing::warn!("Unable to connect to Redis for csrf: {}", err);
            return (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(ErrorResponse {
                    message: "Redis connection error".to_string(),
                    code: "REDIS_ERROR".to_string(),
                }),
            ).into_response();
        }
    };

    let session_id = match jar.get("session_id") {
        Some(cookie) => cookie.value().to_string(),
        None => {
            return (
                StatusCode::UNAUTHORIZED,
                Json(ErrorResponse {
                    message: "Missing or invalid session_id".to_string(),
                    code: "MISSING_SESSION".to_string(),
                }),
            ).into_response();
        }
    };

    let mut csrf_svc = CsrfService::new(redis_conn);
    let ttl_seconds = 600;
    match csrf_svc.create_token(session_id, ttl_seconds).await {
        Ok(token) =>
            Json(CsrfTokenResponse {
                token,
                expires_in: ttl_seconds as usize,
            }).into_response(),
        Err(err) => {
            tracing::error!("CSRF token creation failed: {}", err);
            (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(ErrorResponse {
                    message: "Failed to generate CSRF token".to_string(),
                    code: "INTERNAL_ERROR".to_string(),
                }),
            ).into_response()
        }
    }
}

// PATH:/api/v1/contact-submissions
pub async fn accept_form(
    State(state): State<AppState>,
    ClientIp(ip): ClientIp,
    jar: Cookies,
    Json(data): Json<ContactSubmission>
) -> impl IntoResponse {
    println!("\n\n{:?}", data);

    let client_ip = match ip {
        IpAddr::V4(ipv4) => ipv4.to_string(),
        IpAddr::V6(ipv6) => ipv6.to_string(),
    };

    let redis_conn: ConnectionManager = match state.db_redis.get_connection().await {
        Ok(conn) => conn,
        Err(err) => {
            tracing::warn!("Failed to get Redis connection for bot detector: {}", err);
            return (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(ErrorResponse {
                    message: "Временная ошибка сервера".to_string(),
                    code: "REDIS_ERROR".to_string(),
                }),
            ).into_response();
        }
    };

    let session_id = match jar.get("session_id") {
        Some(cookie) => cookie.value().to_string(),
        None => {
            return (
                StatusCode::UNAUTHORIZED,
                Json(ErrorResponse {
                    message: "Missing or invalid session_id".to_string(),
                    code: "MISSING_SESSION".to_string(),
                }),
            ).into_response();
        }
    };

    let mut csrf = CsrfService::new(redis_conn.clone());
    let mut bot_detector = BotDetectionService::new(redis_conn);
    if let Err(err) = csrf.validate_csrf_token(session_id.as_str(), &data.csrf_token.to_string()).await {
        tracing::warn!("CSRF validation failed from IP {}: {}", client_ip, err);
        return (
            StatusCode::FORBIDDEN,
            Json(ErrorResponse {
                message: "Invalid or expired CSRF token".to_string(),
                code: "CSRF_ERROR".to_string(),
            }),
        ).into_response();
    }

    let validation_errors = BotDetectionService::validate_data_structure(&data);
    if !validation_errors.is_empty() {
        tracing::warn!("Validation errors from IP {}: {:?}", client_ip, validation_errors);
        return (
            StatusCode::BAD_REQUEST,
            Json(ErrorResponse {
                message: validation_errors.join("; "),
                code: "VALIDATION_ERROR".to_string(),
            }),
        ).into_response();
    }

    if !data.privacy_agreement {
        return (
            StatusCode::BAD_REQUEST,
            Json(ErrorResponse {
                message: "Пожалуйста, подтвердите согласие на обработку персональных данных".to_string(),
                code: "VALIDATION_ERROR".to_string(),
            }),
        ).into_response();
    }

    if let Some(ref behavior_data) = data.behavior_data {
        match bot_detector.analyze_behavior(behavior_data, &client_ip).await {
            Ok(is_suspicious) => {
                if is_suspicious {
                    tracing::warn!("Suspicious behavior detected from IP {}", client_ip);
                    return (
                        StatusCode::TOO_MANY_REQUESTS,
                        Json(ErrorResponse {
                            message: "Подозрительная активность обнаружена. Попробуйте позже".to_string(),
                            code: "SUSPICIOUS_BEHAVIOR".to_string(),
                        }),
                    ).into_response();
                }
            }
            Err(err) => {
                tracing::error!("Error analyzing behavior data: {}", err);
            }
        }
    }

    if BotDetectionService::analyze_content_patterns(&data) {
        tracing::warn!("Suspicious content patterns detected from IP {}", client_ip);
        return (
            StatusCode::BAD_REQUEST,
            Json(ErrorResponse {
                message: "Сообщение содержит недопустимый контент".to_string(),
                code: "CONTENT_VIOLATION".to_string(),
            }),
        ).into_response();
    }

    let message_hash = format!("{:x}", md5::compute(format!("{}{}{}", data.name, data.email, data.message)));
    let duplicate_key = format!("message_hash:{}", message_hash);

    match redis::cmd("SET")
        .arg(&duplicate_key)
        .arg("1")
        .arg("NX")
        .arg("EX")
        .arg(3600)
        .query_async::<Option<String>>(&mut bot_detector.redis_conn)
        .await
    {
        Ok(Some(_)) => {}
        Ok(None) => {
            tracing::warn!("Duplicate message detected from IP {}", client_ip);
            return (
                StatusCode::CONFLICT,
                Json(ErrorResponse {
                    message: "Такое сообщение уже было отправлено".to_string(),
                    code: "DUPLICATE_MESSAGE".to_string(),
                }),
            ).into_response();
        }
        Err(err) => {
            tracing::error!("Redis error checking duplicates: {}", err);
        }
    }

    let submission_id = Uuid::new_v4();
    let submission = CreateSubmissionRequest {
        submission_id: submission_id.clone(),
        name: data.name.clone(),
        email: data.email.clone(),
        phone: data.phone.as_ref().map(|phone| {
            let digits: String = phone.chars().filter(|c| c.is_ascii_digit()).collect();
            if digits.len() == 10 {
                format!("+7{}", digits)
            } else if digits.len() == 11 && digits.starts_with('7') {
                format!("+{}", digits)
            } else {
                format!("+7{}", phone)
            }
        }),
        message: data.message.clone(),
    };

    match state.db_postgres.save_submission(submission).await {
        Ok(_) => {
            tracing::info!("Form submission successful: ID={}, IP={}, Email={}", submission_id, client_ip, data.email);
            (
                StatusCode::OK,
                Json(SuccessResponse {
                    message: "Сообщение успешно отправлено".to_string(),
                    submission_id: submission_id.to_string(),
                }),
            ).into_response()
        }
        Err(err) => {
            tracing::error!("Failed to save submission to database: {}", err);

            // Удаляем hash сообщения из Redis (async, игнорируем результат)
            let _ = redis::cmd("DEL")
                .arg(&duplicate_key)
                .query_async::<()>(&mut bot_detector.redis_conn)
                .await;

            (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(ErrorResponse {
                    message: "Внутренняя ошибка сервера. Попробуйте позже".to_string(),
                    code: "DB_ERROR".to_string(),
                }),
            ).into_response()
        }
    }
}