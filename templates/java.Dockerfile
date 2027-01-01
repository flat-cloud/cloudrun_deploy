FROM maven:3.9-eclipse-temurin-21 AS build
WORKDIR /app
COPY pom.xml .
RUN mvn -B dependency:go-offline
COPY src ./src
RUN mvn -B package -DskipTests

FROM eclipse-temurin:21-jre-alpine
COPY --from=build /app/target/*.jar /app.jar
ENV PORT=8080
USER 1000
EXPOSE 8080
# server.port is read by Spring Boot. Other frameworks can read $PORT.
CMD exec java -XX:MaxRAMPercentage=75 -Dserver.port=$PORT -jar /app.jar
