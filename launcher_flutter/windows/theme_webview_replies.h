#pragma once

#include <map>
#include <memory>
#include <utility>

namespace whale_theme {

// WebView2 and Flutter's Windows method replies run on the platform thread.
// An address can be reused immediately by the next theme. Only the original
// lifetime token can authorize a pending response, never the address itself.
class WebViewReplies {
 public:
  template <class Callback>
  static void Bind(const void* view, Callback& callback) {
    auto& token = active_[view];
    if (!token) token = std::make_shared<Token>();
    Guard(token, callback.defaultBehaviour);
    Guard(token, callback.error);
  }

  static void Retire(const void* view) { active_.erase(view); }

 private:
  struct Token {};
  inline static std::map<const void*, std::shared_ptr<Token>> active_;

  template <class Reply>
  static void Guard(std::weak_ptr<Token> owner, Reply& reply) {
    if (!reply) return;
    reply = [owner, run = std::move(reply)](auto&&... args) {
      if (!owner.expired()) run(std::forward<decltype(args)>(args)...);
    };
  }
};

}  // namespace whale_theme
