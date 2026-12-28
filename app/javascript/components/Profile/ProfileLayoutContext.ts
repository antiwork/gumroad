import * as React from "react";

import { ProfileLayoutName } from "$app/parsers/profile";

// The layout of the profile being drawn, for the parts inside it that change with it. Product pages,
// posts and wishlists share those parts but never set a layout, so they keep the classic look.
export const ProfileLayoutContext = React.createContext<ProfileLayoutName>("classic");

export const useProfileLayout = () => React.useContext(ProfileLayoutContext);
