# AndesStay - Despliegue en AWS

Levanta el backend completo (BFF + reservations + catalog + kafka-admin + RabbitMQ) con Docker Compose en un EC2. El único punto público es el API Gateway (`../infra/aws-api-gateway.yaml`); la base de datos es PostgreSQL en Amazon RDS y Kafka es el cluster de 3 brokers del EC2 `andesstay-kafka-server`. Todo vive en la misma VPC y se conecta por IP privada.

```
Frontend React ──> API Gateway (JWT) ──> EC2 backend :8080 BFF ──┬─> reservations :8081 ──┬─> RDS PostgreSQL :5432
                                                                 ├─> catalog :8082 ───────┤
                                                                 └─> kafka-admin :8083    │
                       reservations / catalog / kafka-admin ─────────> EC2 Kafka :29092-29094 (3 brokers)
                       reservations ─────────────────────────────────> RabbitMQ (2 nodos, red Docker)
```

## Infraestructura (cuenta AWS del equipo, us-east-1)

| Recurso | Valor |
|---|---|
| VPC / subred | `vpc-0372a01f26de2af10` / `subnet-07f8f449851a31b05` |
| EC2 backend | `andesstay-backend`, t3.medium, Ubuntu 24.04 (usuario `ubuntu`), IP elástica |
| EC2 Kafka | `andesstay-kafka-server` (IP privada `172.31.45.111`), brokers en 29092-29094, Kafka UI en 127.0.0.1:8088 |
| RDS | `andesstay-postgres` (PostgreSQL, solo IP privada, SSL obligatorio) |
| SG `andesstay-backend-sg` | Entrada: 22 desde la IP del administrador, 8080 para el API Gateway |
| SG `andesstay-kafka-sg` | Agregar entrada TCP 29092-29094 desde `andesstay-backend-sg` |
| SG de la RDS | Agregar entrada TCP 5432 desde `andesstay-backend-sg` |
| API Gateway | HTTP API `andesstay-api` (`nql2se6h17`, stack CloudFormation `andesstay-api` desde `../infra/aws-api-gateway.yaml`): `https://nql2se6h17.execute-api.us-east-1.amazonaws.com`. Ruta `ANY /api/{proxy+}` con JWT de Entra ID y `OPTIONS /api/{proxy+}` sin JWT para el preflight CORS. La ruta `/cognito/api` se crea solo si se entrega `CognitoUserPoolId` |
| Puertos | Solo el BFF (8080) se publica; los demás servicios están en la red interna de Docker |

## Levantar el backend

1. Preparar el EC2 (Docker, swap y los cuatro repositorios en `~/AndesStay`). Pegar `bootstrap-ec2.sh` como *User data* al crear la instancia, o ejecutarlo después:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/Alexdevnanobytes/ms-andesstay-bff/main/deploy/bootstrap-ec2.sh | sudo bash
   ```

2. Crear `ms-andesstay-bff/deploy/.env` a partir de `.env.example` y completar los valores. Ese archivo **nunca se sube al repositorio**.

   | Variable | Descripción |
   |---|---|
   | `ENTRA_TENANT_ID`, `ENTRA_API_CLIENT_ID` | Tenant y app `andesstay-api` de Entra ID |
   | `COGNITO_USER_POOL_ID`, `COGNITO_CLIENT_ID` | User Pool y app client de Cognito (opcional) |
   | `INTERNAL_TOKEN` | Clave larga y aleatoria compartida entre los tres servicios |
   | `DB_URL` | `jdbc:postgresql://<endpoint-rds>:5432/andesstay` |
   | `CATALOG_DB_USER`, `CATALOG_DB_PASSWORD` | Credenciales de la base para catalog |
   | `RESERVATIONS_DB_USER`, `RESERVATIONS_DB_PASSWORD` | Credenciales de la base para reservations |
   | `FRONTEND_ORIGIN` | Origen del frontend para CORS (`http://localhost:4200`) |
   | `RABBITMQ_USER`, `RABBITMQ_PASSWORD` | Credenciales de RabbitMQ (obligatoria la contraseña; no tiene valor por defecto) |
   | `RABBITMQ_ERLANG_COOKIE` | Cookie compartida entre los dos nodos de RabbitMQ |
   | `KAFKA_BOOTSTRAP_SERVERS` | `172.31.45.111:29092,172.31.45.111:29093,172.31.45.111:29094` (IP privada del EC2 de Kafka) |
   | `KAFKA_*_TOPIC`, `KAFKA_*_GROUP` | Opcionales: `reservation-events`, `catalog-events`, `andesstay-reservations-group`, `andesstay-catalog-group` |
   | `JAVA_OPTS_BFF`, `JAVA_OPTS_SERVICES`, `JAVA_OPTS_KAFKA_ADMIN` | Opcionales: memoria de cada JVM (por defecto `-Xmx384m`, kafka-admin `-Xmx256m`) |

3. Construir y levantar:

   ```bash
   cd ~/AndesStay/ms-andesstay-bff/deploy
   docker compose up -d --build
   docker compose ps
   ```

4. Verificar (sin token, el BFF debe responder **401**):

   ```bash
   curl -i http://localhost:8080/api/me
   docker compose logs reservations catalog | grep -E "Flyway|partitions assigned|Started"
   ```

   En el primer arranque Flyway crea las tablas en la RDS (V1-V3) y cada consumidor Kafka recibe sus particiones.

5. Ver los eventos en Kafka UI (túnel SSH al EC2 de Kafka y abrir http://localhost:18088):

   ```bash
   ssh -i <clave.pem> -N -L 127.0.0.1:18088:127.0.0.1:8088 ubuntu@<ip-publica-ec2-kafka>
   ```

Los contenedores usan `restart: unless-stopped`: vuelven a levantarse solos al reiniciar la instancia (por ejemplo, al iniciar de nuevo el Learner Lab).

## API Gateway

```bash
aws cloudformation deploy --stack-name andesstay-api --template-file ../infra/aws-api-gateway.yaml \
  --parameter-overrides EntraTenantId=<tenant> EntraApiClientId=<api-client-id> \
  [FrontendOrigin=<url-frontend>] [CognitoUserPoolId=<pool> CognitoAppClientId=<client>]
```

Sin token responde **401**; el preflight `OPTIONS` desde el origen del frontend responde **200** con los headers CORS.

## Actualizar a una nueva versión

```bash
cd ~/AndesStay
for r in ms-andesstay-bff ms-andesstay-reservations ms-andesstay-catalog ms-andesstay-kafka-admin; do git -C $r pull; done
cd ms-andesstay-bff/deploy && docker compose up -d --build
```

## Problemas comunes

| Síntoma | Causa probable |
|---|---|
| API Gateway responde **503** | El BFF no está corriendo o la integración apunta a otra IP |
| `/api/reservations` o `/api/catalog/...` responden **503** con token válido | reservations o catalog no alcanzan la base: revisar el security group de RDS y `docker compose logs` |
| Logs con `Connection to node ... could not be established` | Falta la regla 29092-29094 en `andesstay-kafka-sg` o el cluster Kafka está detenido |
| `/api/kafka/...` responde **503** | kafka-admin no alcanza los brokers (misma causa) |
| `Connection attempt timed out` hacia la RDS | Falta la regla 5432 en el SG de la RDS |
| Contenedor reiniciándose en bucle | Falta una variable obligatoria en `.env` (`docker compose logs <servicio>`) |
