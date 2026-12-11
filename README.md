# MangaLayer AI

**Estúdio de decomposição e redesenho com IA para mangá, anime e manhwa (iOS + backend de inferência).**

Importe um personagem. O MangaLayer separa rosto, olhos (com íris, pupila, brilho e cílios), sobrancelhas, boca, cabelo (franja, cabelo de trás e mechas), pescoço, braços, roupas e objetos em camadas transparentes.
Depois, **reconstrói o que estava escondido** atrás de cada parte: o rosto sem os olhos, a camisa por baixo do braço, o cabelo atrás do rosto e o fundo atrás do personagem.
As camadas saem prontas para animação, com posição original, ordem (z) e exportação em PSD editável.

```
┌──────────── iPhone / iPad (SwiftUI, pt-BR) ────────────┐        ┌────────── Backend (FastAPI) ──────────┐
│ Importar • Editor (zoom/pan) • Camadas • Máscaras      │ HTTPS  │ Jobs assíncronos (progresso, cancelar, │
│ Toque IA / Pincel / Borracha / Laço • Comparar         │ ─────▶ │ repetir) • chaves por dono • limites    │
│ Redesenho • Assistente (PT/EN) • Exportar PSD/PNG/ZIP  │ ◀───── │ MangaLayer Intelligence Engine          │
│ Motor no aparelho: seleção, Apple Vision, reconstrução │        │  ├ CPU: parser + redesenho cel (padrão) │
└────────────────────────────────────────────────────────┘        │  └ GPU: See-through, SAM 2.1, LaMa,     │
                                                                  │         Grounding DINO (plugáveis)      │
                                                                  └─────────────────────────────────────────┘
```

![Telas do app (screenshots reais dos UI tests no CI)](docs/images/app_screens.png)

## Instalar o app (IPA)

1. Baixe o `.ipa` mais recente em **Releases** (`ios-build-N`) ou em **Actions → iOS – test, archive, IPA → Artifacts**.
2. O build é **sem assinatura**, porque não há certificado Apple configurado. Instale com uma ferramenta de sideload que assina com o seu Apple ID (AltStore, Sideloadly, Esign etc.). Requer iOS 17 ou superior.
3. Para gerar um IPA assinado direto no CI, adicione estes GitHub Secrets: `BUILD_CERTIFICATE_BASE64`, `P12_PASSWORD`, `BUILD_PROVISION_PROFILE_BASE64`, `KEYCHAIN_PASSWORD`, `APPLE_TEAM_ID` e, opcionalmente, `EXPORT_METHOD` (`release-testing` = Ad Hoc, `debugging`, `app-store-connect`).
   Com eles presentes, o workflow usa `xcodebuild -exportArchive` e valida a assinatura.

## Usar

- **No aparelho (offline):** toque em uma área (pontos + e −) para selecionar, ajuste com pincel, borracha ou laço, expanda ou contraia a seleção, extraia para uma camada e reconstrua o fundo.
  O "Separar no aparelho" usa a Visão da Apple para separar o personagem do fundo e redesenha o fundo.
- **Servidor de IA:** em *Ajustes*, informe a URL (HTTPS) e a chave. A chave fica no Keychain.
  Depois use *Análise de IA* (predefinições Rosto, Olhos, Cabelo, Corpo, Roupas, Objetos; detalhamento; força da reconstrução; variações do rosto; mechas) ou o *Assistente* ("Remova os dois olhos e reconstrua o rosto").
  O assistente mostra o plano antes de executar.

## Rodar o backend

```bash
cd backend
pip install -r requirements.txt               # motor CPU + API
export MANGALAYER_API_KEYS="$(python -c 'import secrets;print(secrets.token_urlsafe(32))')"
uvicorn mangalayer.api:app --host 0.0.0.0 --port 8000
```

Em produção, use `backend/deploy/docker-compose.yml` (Caddy com HTTPS automático) e copie `deploy/.env.example` para `deploy/.env`. Nunca faça commit do `.env`.

### Modelos na GPU (opcional, recomendado)

| Variável | Valor | Efeito |
|---|---|---|
| `MANGALAYER_SEGMENTER` | `sam2` | SAM 2.1 para seleção por toque (`MANGALAYER_SAM2_MODEL`, padrão `facebook/sam2.1-hiera-large`) |
| `MANGALAYER_INPAINTER` | `lama` | LaMa TorchScript (`MANGALAYER_LAMA_CHECKPOINT=/models/big-lama.pt`) |
| `MANGALAYER_DETECTOR` | `grounding-dino` | Seleção por texto ("espada") |
| `MANGALAYER_ANALYZER` | `seethrough` | Decomposição See-through (`SEETHROUGH_DIR`, `SEETHROUGH_PYTHON`, `SEETHROUGH_SCRIPT`, `SEETHROUGH_ARGS`) |

Imagem pronta: `docker compose -f deploy/docker-compose.yml --profile gpu up -d api-gpu`.
Se um provedor não carregar, a API volta para o motor CPU e informa o motivo em `/v1/capabilities` (tela *Status dos modelos* no app).
Requisitos e licenças estão em [docs/RESEARCH.md](docs/RESEARCH.md).
Os pesos do See-through **não publicam licença**: revise os termos antes de uso comercial.

### API

| Método | Rota | Descrição |
|---|---|---|
| GET | `/v1/health` | Sem autenticação |
| GET | `/v1/capabilities` | Provedores ativos, limites |
| POST | `/v1/projects` | Upload multipart (`file`, `name`). Valida tipo e tamanho; o original fica somente leitura |
| GET/DELETE | `/v1/projects[/{id}]` | Listar e apagar (o usuário controla a exclusão) |
| POST | `/v1/projects/{id}/jobs` | `{"operation": "analyze\|decompose\|segment\|extract\|reconstruct\|instruct", "params": {...}}` |
| GET | `/v1/jobs/{id}` | Status, progresso, operação atual, erro, resultado |
| POST | `/v1/jobs/{id}/cancel` · `/retry` | Cancelar e repetir |
| GET | `/v1/jobs/{id}/export/{psd\|zip\|ora\|sprites}` | Exportações |
| GET | `/v1/projects/{id}/files/{path}` | Camadas PNG, manifesto, prévia, máscaras |
| POST | `/v1/plan` | Instrução em linguagem natural → plano revisável |

Segurança: Bearer token (só o hash SHA-256 fica em memória e a comparação é em tempo constante), dados isolados por dono, bloqueio de path traversal, limite de requisições e de jobs simultâneos, validação de upload por assinatura de arquivo e proteção contra decompression bomb, `no-store` e HTTPS via proxy.

## Saída pronta para animação

Cada camada é um PNG RGBA **do tamanho do canvas**: a posição nunca se perde.
O `manifest.json` traz `id`, `name`, `category`, `x`, `y`, `width`, `height`, `z_order`, `visible`, `locked`, `reconstruction_status`, `group` e `parent_id`.
O pacote também inclui:
- PSD em camadas reais (RLE, nomes Unicode, visibilidade, composição achatada);
- ZIP;
- prévia;
- sprite sheet com atlas (offsets originais);
- OpenRaster (`.ora`).

O lado esquerdo/direito segue a **perspectiva da imagem**.

## Build e CI

- `.github/workflows/backend.yml`: testes do motor (A–G) e da API (segurança, jobs) no Ubuntu.
- `.github/workflows/ios.yml`, em macOS 15 com o Xcode mais novo: XcodeGen, resolução SPM, testes unitários e **de integração app ↔ backend** (o backend real sobe no runner), `xcodebuild archive` (dispositivo, não simulador), exportação, `scripts/validate_ipa.sh` (Payload, bundle id, Mach-O arm64 com plataforma iOS, versão, ícone, assinatura), artifact e Release.

Desenvolvimento local do app: `brew install xcodegen && cd ios && xcodegen generate && open MangaLayer.xcodeproj`.

## Estrutura

```
backend/   mangalayer/engine (análise, segmentação, redesenho, decomposição, PSD/export, planner)
           mangalayer/providers (See-through, SAM 2, LaMa, Grounding DINO) • api.py • jobs.py • storage.py
           tests/ (personagem sintético com gabarito; testes A–G e API) • Dockerfile(.gpu) • deploy/
ios/       project.yml (XcodeGen) • MangaLayer/ (App, Design, Model, Engine, Network, Features/*) • MangaLayerTests/
scripts/   validate_ipa.sh
docs/      RESEARCH.md • TEST_RESULTS.md • DEVLOG.md
```

## Limitações conhecidas

- O motor CPU é heurístico. Ele vai muito bem em arte cel-shaded com lineart fechado (o caso dos testes), mas em ilustrações com pintura suave, retícula densa ou poses complexas a decomposição automática fica incompleta.
  Nesses casos, use a seleção por toque e o pincel, ou ative os provedores de GPU.
- Os adaptadores de GPU (See-through, SAM 2, LaMa, Grounding DINO) **ainda não foram executados em GPU neste repositório**: o CI não tem GPU.
  Eles seguem as APIs publicadas e caem para o motor CPU se falharem. Valide-os num servidor com GPU antes de ir para produção.
- Separar "cada fio" de cabelo significa separar mechas delimitadas pelo lineart, não fios individuais de 1 px.
- O IPA sai sem assinatura enquanto não houver credenciais Apple nos Secrets.
