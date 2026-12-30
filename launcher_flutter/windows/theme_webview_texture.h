#pragma once

#include <cstdint>
#include <memory>
#include <utility>

namespace whale_theme {

// Flutter holds a raw pointer to the texture, whose callback in turn holds a
// raw pointer to the capture bridge. Stop new captures on the platform thread.
// The unregister completion is the first safe time to release both pointers.
template <class Registrar, class Texture, class Bridge>
void RetireTexture(Registrar* registrar, int64_t id,
                   std::unique_ptr<Texture> texture,
                   std::unique_ptr<Bridge> bridge) {
  bridge->Stop();
  if (id < 0) return;
  auto retiring = std::make_shared<
      std::pair<std::unique_ptr<Texture>, std::unique_ptr<Bridge>>>(
      std::move(texture), std::move(bridge));
  registrar->UnregisterTexture(id, [retiring]() {});
}

}  // namespace whale_theme
