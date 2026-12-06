// NODE DRT V2.1 - l'entree Skin Matte, passee au rendu CPU du DCTL.
// Le plugin la renseigne sur le fil qui lance le rendu ; cpuRender la recopie
// sur chacun de ses fils. Un fil sans rien de renseigne rend comme avant.
#pragma once
#include <cstddef>

namespace nodeone {
struct MatteRef {
    const float* p = nullptr;   // premier pixel de la ligne 0 du tampon (RGBA float), ou null
    std::ptrdiff_t row = 0;     // floats par ligne
    int w = 0, h = 0;
    int src = 0;                // source du masque peau : 0 cle, 1 toute l'image, 2 masque externe
};
inline MatteRef& cpuMatte() { static thread_local MatteRef m; return m; }
} // namespace nodeone
