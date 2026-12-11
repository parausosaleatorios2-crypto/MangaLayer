"""Natural Language AI Controller.

Turns Portuguese / English instructions into an executable, reviewable plan.
The planner is deterministic (keyword grammar with sides, "without"/"sem",
"every"/"cada", reconstruction verbs) and never calls a paid API. A
vision-language model can be added later behind the same `Plan` output.
"""
from __future__ import annotations

import re
import unicodedata
from dataclasses import asdict, dataclass, field

TARGET_WORDS = {
    "eyes": ["olho", "olhos", "eye", "eyes", "iris", "pupila", "pupil", "cilio", "cilios", "eyelash", "eyelashes"],
    "eyebrows": ["sobrancelha", "sobrancelhas", "eyebrow", "eyebrows", "brow", "brows"],
    "mouth": ["boca", "mouth", "labio", "labios", "lips"],
    "face": ["rosto", "face", "cara"],
    "hair": ["cabelo", "cabelos", "hair", "franja", "bangs", "mecha", "mechas", "fio", "fios", "strand", "strands", "lock", "locks"],
    "arms": ["braco", "bracos", "arm", "arms", "mao", "maos", "hand", "hands", "dedo", "dedos", "finger", "fingers"],
    "body": ["corpo", "body", "perna", "pernas", "leg", "legs", "pescoco", "neck", "torso", "tronco", "pe", "pes", "foot", "feet"],
    "clothing": ["roupa", "roupas", "clothing", "clothes", "camisa", "shirt", "casaco", "coat", "jaqueta", "jacket",
                 "sleeve", "gola", "collar", "cinto", "belt", "luva", "gloves", "sapato", "shoes", "armadura", "armor"],
    "objects": ["espada", "sword", "arma", "weapon", "objeto", "object", "acessorio", "accessory", "acessorios",
                "joia", "jewelry", "mascara", "mask", "katana", "lanca", "spear"],
}
ALL_WORDS = ["tudo", "todas", "todos", "everything", "all", "personagem", "character", "completo", "complete", "automatico", "automatic"]
RECON_WORDS = ["reconstru", "reconstruct", "redesenh", "redraw", "preench", "fill", "complet", "limp", "clean", "restaur", "restore"]
REMOVE_WORDS = ["remov", "remove", "tira", "tirar", "apag", "erase", "delete", "sem ", "without"]
SEPARATE_WORDS = ["separ", "extra", "isol", "recort", "cut", "split", "decompo", "camada", "layer", "divid"]
LEFT = ["esquerd", "left"]
RIGHT = ["direit", "right"]
INDIVIDUAL = ["cada", "every", "each", "individual", "individualmente", "individually", "todos os fios"]


def _norm(t: str) -> str:
    t = unicodedata.normalize("NFKD", t.lower()).encode("ascii", "ignore").decode()
    return " " + re.sub(r"\s+", " ", t) + " "


@dataclass
class PlanStep:
    op: str  # analyze | extract | reconstruct | decompose | order | export
    target: str
    side: str | None = None
    detail: str = "detailed"
    description: str = ""
    destructive: bool = False


@dataclass
class Plan:
    instruction: str
    language: str
    steps: list[PlanStep] = field(default_factory=list)
    targets: list[str] = field(default_factory=list)
    reconstruct: bool = True
    requires_confirmation: bool = True
    warnings: list[str] = field(default_factory=list)

    def to_dict(self) -> dict:
        d = asdict(self)
        return d


def _has(t: str, words) -> bool:
    return any((" " + w) in t or w in t for w in words)


def plan_instruction(text: str) -> Plan:
    t = _norm(text)
    pt = any(w in t for w in [" o ", " a ", " os ", " as ", " do ", " da ", "separ", "olho", "cabelo", "rosto", " e "])
    plan = Plan(instruction=text.strip(), language="pt" if pt else "en")
    found = [k for k, ws in TARGET_WORDS.items() if any(re.search(r"\b" + re.escape(w) + r"\b", t) for w in ws)]
    wants_all = _has(t, ALL_WORDS) and not found
    recon = _has(t, RECON_WORDS) or _has(t, REMOVE_WORDS)
    side = "left" if _has(t, LEFT) and not _has(t, RIGHT) else ("right" if _has(t, RIGHT) and not _has(t, LEFT) else None)
    individual = _has(t, INDIVIDUAL)

    # "face without eyes" / "rosto sem olhos": face is the surface to rebuild, eyes are extracted
    without = re.search(r"\b(sem|without)\b(.*)", t)
    removed = []
    if without:
        tail = without.group(2)
        removed = [k for k, ws in TARGET_WORDS.items() if any(re.search(r"\b" + re.escape(w) + r"\b", tail) for w in ws)]

    plan.steps.append(PlanStep("analyze", "all", description="Analisar a ilustração e gerar o mapa semântico"))
    if wants_all or not found:
        plan.targets = ["all"]
        plan.steps.append(PlanStep("decompose", "all", description="Decompor o personagem em todas as camadas detectáveis"))
        if not found and not wants_all:
            plan.warnings.append("Nenhuma parte específica reconhecida; será feita a decomposição completa.")
    else:
        targets = list(dict.fromkeys(found))
        plan.targets = targets
        for tg in targets:
            if tg == "face" and (removed or "eyes" in targets):
                continue  # the face is the reconstructed base, handled below
            sides = [side] if side else ([None] if tg not in ("eyes", "eyebrows", "arms") else ["left", "right"])
            for sd in sides:
                plan.steps.append(PlanStep(
                    "extract", tg, side=sd, detail="individual" if individual else "detailed",
                    description=_desc_extract(tg, sd, individual)))
        rebuild_face = any(x in targets for x in ("eyes", "eyebrows", "mouth")) or "face" in targets
        if rebuild_face:
            what = ", ".join(_pt(x) for x in (removed or [x for x in targets if x in ("eyes", "eyebrows", "mouth")])) or "detalhes"
            plan.steps.append(PlanStep("reconstruct", "face", description=f"Reconstruir o rosto sem: {what}", destructive=True))
        elif recon:
            for tg in targets:
                plan.steps.append(PlanStep("reconstruct", f"behind:{tg}", description=f"Reconstruir a área escondida atrás de: {_pt(tg)}", destructive=True))
        if individual and "hair" in targets:
            plan.warnings.append("Fios individuais: a separação fio a fio usa as regiões delimitadas pelo lineart; revise e corrija com o pincel.")
    plan.reconstruct = True
    plan.steps.append(PlanStep("order", "all", description="Inferir a ordem das camadas (oclusão)"))
    plan.steps.append(PlanStep("export", "layers", description="Gerar camadas transparentes com coordenadas originais"))
    plan.requires_confirmation = any(s.destructive for s in plan.steps)
    return plan


_PT = {"eyes": "olhos", "eyebrows": "sobrancelhas", "mouth": "boca", "face": "rosto", "hair": "cabelo",
       "arms": "braços e mãos", "body": "corpo", "clothing": "roupas", "objects": "objetos"}


def _pt(k: str) -> str:
    return _PT.get(k, k)


def _desc_extract(tg, side, individual) -> str:
    s = {"left": " (lado esquerdo)", "right": " (lado direito)", None: ""}[side]
    ind = " individualmente" if individual else ""
    return f"Extrair {_pt(tg)}{s}{ind} em camada transparente"
