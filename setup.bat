copy gddocker\compose.yml docker-compose.yml
docker image prune -f
docker builder prune -a
docker compose build
