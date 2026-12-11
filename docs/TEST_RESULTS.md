# Resultados dos testes

Todos os números abaixo vêm de execuções reais no GitHub Actions. Os testes medem a saída de verdade (IoU, erro de reconstrução, PSNR, leitura do PSD, rede), e não apenas se a tela existe.

## Backend (Ubuntu, Python 3.12): 21 testes

A imagem de teste é um personagem cel-shaded desenhado proceduralmente (`backend/tests/synthetic.py`), com gabarito de cada parte e do que existe por trás dela.

| Teste | Critério | Resultado |
|---|---|---|
| **A** Separação básica | ≥15 camadas visíveis; categorias rosto, olho, franja, cabelo de trás, braço, roupa, arma e fundo | 28 camadas (23 visíveis + 5 variações) ✅ |
| **B** Extração dos olhos | IoU de cada olho com o gabarito > 0,85; camadas no tamanho do canvas, na posição original; íris, pupila e brilho separados | IoU 0,97 / 0,97 ✅ |
| **C** Rosto sem olhos | Sem buracos; erro médio < 6 nas áreas dos olhos; < 1 % de traços escuros; boca e sobrancelhas mantidas; nenhum resto da franja na testa | MAE 0,82 (p99 = 4); 0 px escuros na testa ✅ |
| **D** Cabelo | IoU da franja > 0,7; fios de 2 px dentro da franja preservados (> 95 %); ≥4 mechas individuais | IoU 0,958; 12 mechas ✅ |
| **E** Oclusão | Camisa sob o braço: cobertura > 90 % e MAE < 15; fundo atrás do personagem MAE < 3 | Cobertura 99,9 %, MAE 5,63; fundo MAE 0,0 ✅ |
| **F** Recomposição | PSNR da composição das camadas visíveis vs original > 45 dB; z estritamente ordenado; cabelo de trás < rosto < olho < franja; roupa < braço | PSNR 99 dB (idêntico) ✅ |
| **G** Exportação | PSD lido de volta: posição, nome Unicode, visibilidade e pixels idênticos; aberto pelo **psd-tools** (leitor independente); ZIP com manifesto, PSD, prévia, sprite sheet e ORA; PNGs RGBA no tamanho do canvas | ✅ |
| Toque | Toque no branco do olho direito → olho inteiro (IoU > 0,75), sem pegar o outro olho; ponto negativo remove a região | IoU 1,0 ✅ |
| Caixa | Caixa ao redor da espada → espada (IoU > 0,5) | ✅ |
| Generalização | Outro personagem (384 px, sem franja, braço e espada) | PSNR > 45, rosto sem olhos MAE < 8 ✅ |
| Força / regenerar | Força 0 = original; nova variação = resultado diferente; nada fora do buraco é alterado | ✅ |
| Planner | PT e EN; lado esquerdo; "cada fio"; confirmação para operações destrutivas | ✅ |
| API | Autenticação; upload inválido rejeitado; job decompose → progresso → resultado → PSD/ZIP; isolamento entre donos; path traversal bloqueado; repetir; cancelar; segment, extract, reconstruct, instruct; plano; exclusão; limite de taxa (429) | ✅ |

![Resultados do motor](images/engine_results.png)

## iOS (macOS 15, Xcode 26.3, simulador iPhone): 14 testes

| Teste | O que verifica | Resultado |
|---|---|---|
| `EngineTests` (9) | Toque absorve íris e contorno; ponto negativo; reconstrução do olho vira pele (erro < 12) sem tocar fora do buraco; recorte + placa = original exato; máscara; CRC do ZIP; cabeçalho, contagem de camadas e nomes Unicode do PSD; coordenadas no manifesto; PNG mantém o alfa | ✅ |
| `BackendIntegrationTests` (3) | O `APIClient` **do app** contra o backend real no runner: health, capabilities, upload, job decompose com progresso, download das camadas, olho direito na posição original, variação "Rosto sem olhos", recomposição no aparelho = original (diferença ≤ 2), PSD gerado no aparelho; toque via API; plano PT. O `EditorModel` roda a decomposição pelo servidor, salva localmente e o Desfazer restaura | ✅ |
| `MangaLayerUITests` (2) | Onboarding → início → projetos → ajustes ("Testar conexão" sem servidor mostra orientação) → novo projeto (Fotos e Arquivos). No editor com projeto de exemplo: a análise de IA abre; fechar; ferramenta Toque IA; toque no canvas mostra a barra de seleção; Expandir; Extrair (alerta, nome) cria a 2ª camada na lista; Pincel mostra o controle de tamanho; Desfazer e Refazer; Exportar abre a folha de compartilhamento | ✅ |

Os screenshots reais da execução (onboarding, início, projetos, ajustes, importação, análise, editor, seleção por toque, camada extraída, exportação e compartilhamento) vão anexados a cada Release como `ui-screenshots.zip`.

## IPA

`scripts/validate_ipa.sh` em todas as execuções:
- zip íntegro;
- `Payload/MangaLayer.app`;
- bundle `com.mangalayer.studio`;
- executável Mach-O **arm64** com `LC_BUILD_VERSION` plataforma 2 (iPhone, não simulador), iOS 17.0+;
- versão 0.1.0 (1);
- `Assets.car` (ícone).

Verificação independente do IPA baixado do Release: `DTPlatformName = iphoneos`, SDK iphoneos 26.2.

Assinatura: **sem assinatura**, porque não há certificado Apple nos Secrets. Instale com uma ferramenta de sideload.

## O que não foi testado

- Os provedores de GPU (See-through, SAM 2.1, LaMa, Grounding DINO): o CI não tem GPU.
- A instalação num iPhone físico.
- Ilustrações reais de mangá ou anime: só foram usados personagens sintéticos com gabarito. Nenhuma imagem de referência foi anexada à solicitação.
