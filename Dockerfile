# SettleSafe demo — serves the static app/ folder.
# The app itself runs entirely in the browser and talks to Aevum Testnet.
FROM python:3.12-alpine
WORKDIR /srv
COPY app/ ./app/
EXPOSE 8080
CMD ["python3", "-m", "http.server", "8080", "--directory", "app"]
