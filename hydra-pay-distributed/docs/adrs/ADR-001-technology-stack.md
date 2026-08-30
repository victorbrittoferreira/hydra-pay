# ADR-001: Core Technology Stack

## Status
Accepted

## Context
The distributed Hydra must comply with the thesis constraints for Java 21, Spring Boot 3.x, PostgreSQL, and RabbitMQ.

## Decision
Adopt Java 21, Spring Boot 3.4.x, PostgreSQL, and RabbitMQ for asynchronous processing.

## Consequences
- Event-driven settlement is enabled via RabbitMQ.
- PostgreSQL remains the system of record.
