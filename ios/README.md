# Sofá para iPad

O Sofá Player como app nativo de iPad (SwiftUI + VLC), para instalar com a AltStore.

- **Entra com a sua conta do Stremio** (e-mail e senha, ou a chave de autenticação). Os addons, a biblioteca e o
  Continuar assistindo vêm da conta; a posição volta pro Stremio a cada 30 s, então a TV e o iPad continuam do mesmo
  ponto. A chave fica só no Keychain do iPad: o app não leva nenhuma chave dentro, e o `.ipa` pode ser público.
- **Home** igual à das TVs: destaque, Continuar assistindo, a curadoria da semana (`picks.json` do GitHub Pages,
  mudável em Ajustes), as linhas da curadoria intercaladas com os catálogos do Cinemeta e dos seus addons.
- **Fontes**: as dos seus addons de stream (AIOStreams etc.), ordenadas como em `client/proto/ranking.js`, com o teto
  de qualidade do iPad (1080p por padrão, 4K em Ajustes). Se uma fonte falha, a próxima entra sozinha no mesmo ponto.
- **Player**: VLC (MKV, HEVC, DTS, TrueHD, legendas embutidas), legenda pt-BR do OpenSubtitles quando o áudio não é
  português, próximo episódio do mesmo release (`bingeGroup`).

## Build

O GitHub Actions (`.github/workflows/ios.yml`, macOS) gera o projeto com XcodeGen, instala o MobileVLCKit pelo
CocoaPods e faz um `.ipa` sem assinatura a cada push que mexe em `ios/`. Ele fica no artefato da execução e na
pré-release `ipad` do repositório (pré-release, para nunca virar a "latest" que o TizenBrew lê).

No Mac: `brew install xcodegen`, depois `cd ios && xcodegen generate && pod install` e abra `Sofa.xcworkspace`.

## Instalar com a AltStore

1. No iPad, abra a pré-release `ipad` no Safari e baixe `Sofa.ipa` (vai para Arquivos → Downloads).
2. Na AltStore: *My Apps* → **+** → escolha `Sofa.ipa`. Com Apple ID gratuito, a assinatura vale 7 dias; a AltStore
   renova sozinha quando o iPad e o AltServer estão na mesma rede.
