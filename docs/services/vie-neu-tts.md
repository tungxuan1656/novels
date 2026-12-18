# VieNeu-TTS Server – Client Integration Guide

**Version:** 1.0  
**Service:** VieNeu-TTS  
**Protocol:** HTTP / REST API  
**API Compatibility:** OpenAI-compatible Speech API  
**Port:** `18190`

---

## 1. Overview

VieNeu-TTS is a self-hosted Text-to-Speech (TTS) service that converts Vietnamese text into natural-sounding speech through an HTTP API.

The server provides an OpenAI-compatible Audio API interface, allowing client applications to integrate speech generation without having to deploy or manage the underlying AI model.

### Key Features

- Convert Vietnamese text into speech.
- Support multiple voice options.
- Generate audio in WAV and PCM formats.
- Support standard audio responses and streaming.
- Provide APIs for retrieving and managing available voices.
- Accessible through a private Tailscale network.
- No AI model or inference runtime required on the client side.

## 2. Server Connection

### Base URL

```
http://<SERVER_IP>:18190/v1
```

Where:

- `SERVER_IP`: The Tailscale IP address of the server.
- `18190`: The HTTP service port.
- `/v1`: API version prefix.

Example:

```
http://100.x.x.x:18190/v1
```

The client must be connected to the same Tailscale network or have an appropriate network route to access the server.

### Authentication

Authentication depends on the server's current API key configuration.

If API key authentication is enabled, include the following HTTP header:

```
Authorization: Bearer YOUR_API_KEY
```

If the server is configured without API key authentication, this header can be omitted.

Avoid hardcoding API keys directly into application source code.

## 3. API Endpoints


| Method | Endpoint           | Description               |
| ------ | ------------------ | ------------------------- |
| GET    | `/health`          | Check server health       |
| GET    | `/v1/models`       | Retrieve available models |
| GET    | `/v1/voices`       | Retrieve available voices |
| POST   | `/v1/voices`       | Create a voice            |
| POST   | `/v1/audio/speech` | Convert text into speech  |


The server also provides automatically generated OpenAPI/Swagger documentation through its configured documentation interface.

## 4. API Reference

### 4.1. Health Check

Check whether the TTS server is running and accessible.

**Request**

```
GET /health
```

**cURL**

```
curl http://SERVER_IP:18190/health
```

Clients can use this endpoint to verify connectivity before sending TTS requests.

### 4.2. Get Models

Retrieve the list of TTS models supported by the server.

**Request**

```
GET /v1/models
```

**cURL**

```
curl http://SERVER_IP:18190/v1/models
```

Default model:

```
vieneu-v3-turbo
```

### 4.3. Get Voices

Retrieve the available voice options.

**Request**

```
GET /v1/voices
```

**cURL**

```
curl http://SERVER_IP:18190/v1/voices
```

Clients should call this endpoint during initialization or whenever the voice list needs to be refreshed.

### 4.4. Create Voice

Create or register a voice through the API.

**Request**

```
POST /v1/voices
Content-Type: application/json
```

The exact request payload depends on the server's voice schema. Refer to the OpenAPI documentation for required fields and supported parameters.

### 4.5. Text-to-Speech

The primary endpoint for converting text into speech.

**Request**

```
POST /v1/audio/speech
Content-Type: application/json
```

**Request Body**

```
{
  "model": "vieneu-v3-turbo",
  "input": "Hello! This is a Vietnamese text-to-speech service.",
  "voice": "default",
  "response_format": "wav"
}
```

**Parameters**


| Parameter         | Type    | Description                      |
| ----------------- | ------- | -------------------------------- |
| `model`           | string  | TTS model to use                 |
| `input`           | string  | Text to be converted into speech |
| `voice`           | string  | Voice identifier                 |
| `response_format` | string  | Output audio format              |
| `stream_format`   | string  | Audio response delivery method   |
| `sample_rate`     | integer | Audio sample rate                |


Default model: `vieneu-v3-turbo`.

**Supported audio formats:**

- `wav`
- `pcm`

**Supported streaming formats:**

- `audio`
- `sse`

**Supported sample rates:**

- 48000 Hz
- 24000 Hz
- 16000 Hz
- 8000 Hz

Additional sampling parameters are supported depending on the server schema.

Note: `speed` and `instructions` are currently accepted by the API but are not applied during speech generation.

## 5. Integration Examples

### cURL

Convert text into a WAV audio file:

```
curl -X POST \
  "http://SERVER_IP:18190/v1/audio/speech" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "vieneu-v3-turbo",
    "input": "Hello! Welcome to our application.",
    "voice": "default",
    "response_format": "wav"
  }' \
  --output speech.wav
```

If API key authentication is enabled, add:

```
-H "Authorization: Bearer YOUR_API_KEY"
```

### JavaScript

```
const response = await fetch(
  "http://SERVER_IP:18190/v1/audio/speech",
  {
    method: "POST",
    headers: {
      "Content-Type": "application/json"
    },
    body: JSON.stringify({
      model: "vieneu-v3-turbo",
      input: "Hello!",
      voice: "default",
      response_format: "wav"
    })
  }
);

if (!response.ok) {
  throw new Error(`TTS error: ${response.status}`);
}

const audioBlob = await response.blob();
```

The client can save the resulting `audioBlob` as a file or pass it to an audio playback engine.

## 6. Client Integration Recommendations

### Connection Management

- Store the Base URL in application configuration.
- Avoid hardcoding the server IP address in multiple places.
- Check server availability using `/health`.
- Handle network errors and request timeouts.
- Implement appropriate retry logic.

### Voice Management

- Retrieve available voices from `/v1/voices`.
- Avoid hardcoding the entire voice list.
- Store the user's selected voice in local preferences.

### Audio Processing

- Prefer WAV for compatibility and straightforward integration.
- Use PCM when direct audio processing is required.
- Select a sample rate compatible with the audio playback engine.
- Consider streaming for long-form content to improve user experience.

### Security

- Access the server only through the authorized Tailscale network.
- Do not expose the service directly to the public Internet.
- Do not store API keys in source code when authentication is enabled.

## 7. Error Handling

Clients should handle at least the following HTTP status codes:


| HTTP Status | Description                     | Recommended Action         |
| ----------- | ------------------------------- | -------------------------- |
| 200         | Request successful              | Process the audio response |
| 400         | Invalid request                 | Validate request payload   |
| 401         | Authentication failed           | Check API key              |
| 404         | Endpoint not found              | Verify request URL         |
| 422         | Invalid parameters              | Check API schema           |
| 500         | Internal server error           | Retry with limits          |
| 503         | Service temporarily unavailable | Retry later                |


Avoid repeatedly retrying requests that return 400 or 401 errors.

## 8. Integration Architecture

```
┌─────────────────────────────┐
│       Client Application    │
│                             │
│  iOS / Swift                │
│  Android                    │
│  Web / Backend              │
└──────────────┬──────────────┘
               │
               │ HTTP REST API
               │ Tailscale Network
               ▼
┌─────────────────────────────┐
│        VieNeu-TTS Server    │
│                             │
│        Port: 18190          │
│                             │
│  /v1/models                 │
│  /v1/voices                 │
│  /v1/audio/speech           │
│  /health                    │
└──────────────┬──────────────┘
               │
               ▼
┌─────────────────────────────┐
│       VieNeu-TTS Engine     │
│                             │
│       ONNX Runtime / CPU    │
│       Text-to-Speech        │
└──────────────┬──────────────┘
               │
               ▼
         Audio Response
```

## 9. Summary

VieNeu-TTS provides an independent HTTP API for integrating Vietnamese text-to-speech capabilities into client applications.

The integration process is straightforward:

1. Connect to the server using the provided Base URL.
2. Retrieve available models and voices if needed.
3. Send text to `/v1/audio/speech`.
4. Receive and process the generated audio.

Client applications do not need to install AI models, ONNX Runtime, or any inference-related dependencies.

**The server handles the entire TTS generation process. The client is only responsible for sending requests and consuming the generated audio.**