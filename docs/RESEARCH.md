# Pesquisa técnica e escolha da stack

Estado verificado em dezembro de 2026. Confira as licenças de novo antes de qualquer uso comercial.

## Comparação

| Tecnologia | Papel no MangaLayer | Pontos fortes | Limitações | Licença (código / pesos) | Integração |
|---|---|---|---|---|---|
| **See-through** (shitagaki-lab, SIGGRAPH 2026) | Decomposição semântica completa (até 23 camadas), inpainting das áreas ocultas e ordem por profundidade | Feito para personagens de anime. LayerDiff 3D gera camadas transparentes já reconstruídas, e o Marigold dá a pseudoprofundidade. Exporta PSD | Pipeline de pesquisa, não é SDK. Precisa de cerca de 12–16 GB de VRAM a 1280 px (≈8 GB com NF4 ou block swap). Pode levar minutos por imagem | Código Apache-2.0 / **os model cards não informam licença** | `providers/seethrough.py` roda o `inference_psd.py` oficial como subprocesso num worker com GPU e converte o PSD em camadas MangaLayer |
| **SAM 2.1** (Meta) | Segmentação interativa (pontos positivos e negativos, caixa) | Máscaras precisas, `SAM2ImagePredictor` com cache por imagem | Não é específico para anime. A máscara pode vazar além do lineart | Apache-2.0 / Apache-2.0 | `providers/sam2.py`, com absorção do lineart e do interior fechado |
| **LaMa** (big-lama) | Reconstrução (inpainting) | Contexto global rápido (FFC). Generaliza até ~2k | Treinado em fotos (Places): sem ajuda, borra o lineart e o cel shading | Apache-2.0 | `providers/lama.py` (TorchScript). Preenche antes o que está fora do contexto e depois continua os contornos |
| **Grounding DINO** | Detecção por texto ("espada", "mão") → caixa → SAM 2 | Vocabulário aberto | Menos preciso em ilustrações | Apache-2.0 | `providers/grounding.py` via `transformers` |
| **Marigold** | Profundidade | Já vem afinado para anime no See-through | Pesado | Apache-2.0 (código) | Usado através do See-through. O orquestrador aceita `depth` para refinar o z-order |
| **LayerDiffusion** | Geração de camadas transparentes | Base do LayerDiff 3D | SDXL, pesado | Apache-2.0 (código) | Através do See-through |
| **Core ML** | Inferência no aparelho | Sem servidor | SAM 2 e LaMa em Core ML existem como ports da comunidade (ex.: CoreMLaMa), com tamanho e memória altos no iPhone | — | Ainda não embarcado. O app usa Apple Vision (recorte do personagem) e o motor nativo descrito abaixo |

## Decisão

1. Arquitetura **cliente iOS + backend de inferência** com provedores trocáveis (`MANGALAYER_ANALYZER/SEGMENTER/INPAINTER/DETECTOR`).
   O app e a API não mudam quando o modelo muda.
2. **Motor CPU próprio, sempre disponível.** Foi feito para arte cel-shaded e é o que os testes automatizados medem:
   - Lineart: traços escuros e finos. Preenchimentos escuros largos não contam como linha, mas a tinta sobre eles é mantida.
   - Parser heurístico. Os buracos na pele do rosto dão olhos, boca e sobrancelhas. As subpartes do olho são separadas por cor e luminância. A franja é a região do cabelo sobre a elipse estimada do rosto. Braços são componentes de pele alongados; armas, componentes finos e pouco saturados; roupas, clusters de cor.
   - Reconstrução em 3 passes: membrana push-pull só com o contexto permitido, depois snap para a paleta da borda (cel), depois continuação geométrica dos contornos que atravessam o buraco.
   - Superfícies ocultas: o hull de cada camada ∩ as camadas da frente ∩ regiões fechadas pela própria camada.
3. **Caminho GPU recomendado:** See-through (análise e decomposição), SAM 2.1 (toque), LaMa (redesenho) e Grounding DINO (texto).
4. **No aparelho (offline):** seleção por toque com crescimento de região e barreira de lineart, Apple Vision `VNGenerateForegroundInstanceMaskRequest`, reconstrução nativa em Swift (mesmo algoritmo) e exportadores nativos (PSD, ZIP, JSON, sprite sheet).

## Por que não embutir os modelos no IPA

O See-through usa SDXL (LayerDiff 3D), Marigold e detectron2/SAM, com vários GB de pesos, CUDA e 8–16 GB de VRAM.
Isso não cabe num IPA nem na memória de um iPhone. Por isso a inferência pesada fica num servidor com GPU (`backend/Dockerfile.gpu`).
