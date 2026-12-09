# frozen_string_literal: true

# The Meta app that runs Instagram API with Unified Login, separate from FACEBOOK_APP_*.
INSTAGRAM_APP_ID = GlobalConfig.get("INSTAGRAM_APP_ID")
INSTAGRAM_APP_SECRET = GlobalConfig.get("INSTAGRAM_APP_SECRET")
# That app's login configurations: profile only, and profile plus publishing.
INSTAGRAM_LOGIN_CONFIG_ID = GlobalConfig.get("INSTAGRAM_LOGIN_CONFIG_ID")
INSTAGRAM_PUBLISH_CONFIG_ID = GlobalConfig.get("INSTAGRAM_PUBLISH_CONFIG_ID")
INSTAGRAM_API_VERSION = GlobalConfig.get("INSTAGRAM_API_VERSION", "v25.0")
