# =============================================================================
# Multi-stage Dockerfile for Java Spring Boot
# Stage 1: Extract layers (improves cache efficiency)
# Stage 2: Minimal JRE runtime image
# =============================================================================

# ── Stage 1: Layer extraction ─────────────────────────────────────────────────
FROM eclipse-temurin:21-jre AS builder
WORKDIR /app

# Copy the fat JAR built by Maven
COPY target/*.jar app.jar

# Spring Boot layered JAR extraction for better Docker caching
RUN java -Djarmode=layertools -jar app.jar extract

# ── Stage 2: Runtime ──────────────────────────────────────────────────────────
FROM eclipse-temurin:21-jre AS runtime

# Create non-root user (matches podSecurityContext in Helm values)
RUN groupadd --gid 2000 appgroup && \
    useradd  --uid 1000 --gid 2000 --no-create-home appuser

WORKDIR /app

# Copy extracted layers (ordered by change frequency — cache-friendly)
COPY --from=builder /app/dependencies/          ./
COPY --from=builder /app/spring-boot-loader/    ./
COPY --from=builder /app/snapshot-dependencies/ ./
COPY --from=builder /app/application/           ./

USER appuser

EXPOSE 8080

# Health check (Kubernetes readiness/liveness probes are preferred, but this
# also works for local docker run testing)
HEALTHCHECK --interval=30s --timeout=5s --start-period=45s --retries=3 \
  CMD wget -qO- http://localhost:8080/actuator/health || exit 1

ENTRYPOINT ["java", \
  "-XX:+UseContainerSupport", \
  "-XX:MaxRAMPercentage=75.0", \
  "org.springframework.boot.loader.launch.JarLauncher"]
