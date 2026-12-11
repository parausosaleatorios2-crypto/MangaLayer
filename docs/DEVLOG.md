# Log de desenvolvimento

## 2026-12-10/11

- **GitHub:** a conta `parausosaleatorios2-crypto` já tinha outros projetos (NovaEditor, Motionix, NovaIOS…), nenhum relacionado a este. O repositório `MangaLayer` foi criado vazio pelo dono e todo o trabalho foi para `main`. O workflow do NovaEditor (IPA sem assinatura) serviu de referência de formato.
- **Pesquisa** (ver `RESEARCH.md`):
  - See-through: código Apache-2.0, pesos sem licença declarada, 12–16 GB de VRAM.
  - SAM 2.1: Apache-2.0.
  - LaMa: Apache-2.0, com port para Core ML (CoreMLaMa).
  - Decisão: cliente iOS + backend com provedores trocáveis e um motor CPU próprio, sempre disponível e testável no CI.
- **Motor CPU.** Problemas encontrados e corrigidos durante os testes:
  - O detector de lineart tratava preenchimentos escuros (sombra do cabelo, sombra da camisa) como linha, o que unia regiões. Agora ele descarta áreas escuras largas, mas mantém a tinta mais escura sobre elas e as junções grossas.
  - A estimativa de fundo pegava a cor do contorno quando o personagem tocava a borda. Agora uma cor só conta como fundo se aparecer em pelo menos dois lados da imagem.
  - A continuação de lineart por propagação de densidade criava faixas escuras. Foi trocada por pareamento geométrico de entradas colineares.
  - O hull calculado por peça impedia reconstruir a camisa dividida pelo braço. Agora é um hull único por camada.
  - A franja não era detectada porque o rosto visível termina abaixo dela. A elipse do rosto agora é ancorada no queixo, com altura de cerca de 1,15× a largura.
  - Na seleção por toque, a íris que encosta no contorno não ficava "fechada". Agora os traços pequenos inteiros que tocam a seleção são absorvidos.
  - Pontos negativos apagavam regiões vizinhas de cor parecida. Agora eles são locais.
  - Restos da linha da franja (contorno de 6 px) ficavam na testa reconstruída. A posse dos contornos agora usa uma tolerância proporcional à espessura do traço, com teste de regressão.
- **API:** jobs serializavam um `threading.Event` (erro interno), corrigido. Os testes de polling batiam no limitador de taxa: o limite foi elevado nesses testes e ganhou um teste próprio.
- **iOS:**
  - SwiftUI, iOS 17, pt-BR.
  - Motor no aparelho em Swift: lineart, seleção por toque, push-pull com paleta cel e continuação de contornos, Apple Vision.
  - Exportadores nativos (PSD RLE com nomes Unicode, ZIP, manifesto, sprite sheet).
  - Projeto gerado por XcodeGen.
- **CI:**
  - Backend no Ubuntu.
  - iOS no macOS 15 com Xcode 26.3: testes unitários e de integração com o backend real rodando no runner, UI tests com screenshots, archive para dispositivo, IPA, validação e Release.
- **Bug encontrado pelos testes de integração:** baixar ~28 PNGs de camadas em paralelo, mais o polling, estourava o limite de 120 req/min (HTTP 429). Correções:
  - os arquivos de resultado ganharam um orçamento próprio, 10× maior;
  - o 429 agora traz `Retry-After`;
  - o cliente iOS faz backoff, limita a 6 downloads simultâneos e consulta o progresso a cada 0,8 s.
- **Polimento guiado pelos screenshots do CI:** o título do editor e o botão Exportar estavam espremidos, e os rótulos da barra de seleção, truncados.
