# syntax=docker/dockerfile:1
FROM maven:3.9-eclipse-temurin-17 AS build
WORKDIR /workspace
COPY pom.xml .
# Cache mount keeps ~/.m2 across builds, so a pom change re-resolves only what is missing.
RUN --mount=type=cache,target=/root/.m2 mvn -B -ntp -q dependency:go-offline
COPY src ./src
RUN --mount=type=cache,target=/root/.m2 mvn -B -ntp -DskipTests package

# Custom JRE: java.se plus the jdk.* modules Netty/Byte Buddy (jdk.unsupported),
# nested JAR loading (jdk.zipfs) and Actuator JMX (jdk.management) need.
FROM eclipse-temurin:17-jdk-alpine AS jre
RUN jlink --add-modules 'java.se,jdk.crypto.ec,jdk.unsupported,jdk.zipfs,jdk.management' \
    --strip-debug --no-man-pages --no-header-files --compress=2 \
    --output /opt/runtime

FROM alpine:3.22
RUN addgroup -S seatflow && adduser -S seatflow -G seatflow
WORKDIR /app
COPY --from=jre /opt/runtime /opt/java
COPY --from=build --chown=seatflow:seatflow /workspace/target/seatflow-*.jar app.jar
EXPOSE 8080
USER seatflow:seatflow
ENTRYPOINT ["/opt/java/bin/java", "-XX:MaxRAMPercentage=75.0", "-XX:+ExitOnOutOfMemoryError", "-jar", "app.jar"]
