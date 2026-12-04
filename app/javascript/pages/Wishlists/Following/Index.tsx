import { BookmarkX, DotsHorizontalRounded } from "@boxicons/react";
import { usePage } from "@inertiajs/react";
import React from "react";

import { unfollowWishlist } from "$app/data/wishlists";
import { cast } from "$app/utils/cast";
import { assertResponseError } from "$app/utils/request";

import { Layout } from "$app/components/Library/Layout";
import { Popover, PopoverContent, PopoverTrigger } from "$app/components/Popover";
import { showAlert } from "$app/components/server-components/Alert";
import { Avatar } from "$app/components/ui/Avatar";
import { Menu, MenuItem } from "$app/components/ui/Menu";
import { Placeholder, PlaceholderImage } from "$app/components/ui/Placeholder";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";

import placeholder from "$assets/images/placeholders/wishlists-following.png";

export type Wishlist = {
  id: string;
  name: string;
  url: string;
  creator: {
    name: string;
    profile_url: string;
    avatar_url: string;
  };
  product_count: number;
};

export type Creator = {
  id: string;
  name: string;
  profile_url: string;
  avatar_url: string;
};

type Props = {
  wishlists: Wishlist[];
  creators: Creator[];
};

export default function WishlistsFollowingPage() {
  const { wishlists: preloadedWishlists, creators } = cast<Props>(usePage().props);

  const [wishlists, setWishlists] = React.useState<Wishlist[]>(preloadedWishlists);

  const destroy = async (wishlist: Wishlist) => {
    setWishlists(wishlists.filter(({ id }) => id !== wishlist.id));
    try {
      await unfollowWishlist({ wishlistId: wishlist.id });
      showAlert(`You are no longer following ${wishlist.name}.`, "success");
    } catch (e) {
      assertResponseError(e);
      showAlert("Sorry, something went wrong. Please try again.", "error");
    }
  };

  return (
    <Layout selectedTab="following_wishlists">
      <section className="p-4 md:p-8">
        {creators.length > 0 || wishlists.length > 0 ? (
          <div className="grid gap-8">
            {creators.length > 0 ? (
              <div className="grid gap-4">
                <h2>Creators you follow</h2>
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead>Creator</TableHead>
                      <TableHead>Store</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {creators.map((creator) => (
                      <TableRow key={creator.id}>
                        <TableCell>
                          <a
                            href={creator.profile_url}
                            style={{ display: "flex", alignItems: "center", gap: "var(--spacer-2)" }}
                          >
                            <Avatar src={creator.avatar_url} />
                            <span>{creator.name}</span>
                          </a>
                        </TableCell>
                        <TableCell>
                          <a href={creator.profile_url}>{creator.profile_url}</a>
                        </TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              </div>
            ) : null}
            {wishlists.length > 0 ? (
              <div className="grid gap-4">
                <h2>Wishlists you follow</h2>
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead>Wishlist</TableHead>
                      <TableHead>Products</TableHead>
                      <TableHead>Creator</TableHead>
                      <TableHead />
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {wishlists.map((wishlist) => (
                      <TableRow key={wishlist.id}>
                        <TableCell>
                          <a href={wishlist.url} target="_blank" rel="noreferrer" style={{ textDecoration: "none" }}>
                            <h4>{wishlist.name}</h4>
                          </a>
                          <a href={wishlist.url} target="_blank" rel="noreferrer">
                            <small className="block">{wishlist.url}</small>
                          </a>
                        </TableCell>
                        <TableCell>{wishlist.product_count}</TableCell>
                        <TableCell>
                          <a
                            href={wishlist.creator.profile_url}
                            style={{ display: "flex", alignItems: "center", gap: "var(--spacer-2)" }}
                          >
                            <Avatar src={wishlist.creator.avatar_url} />
                            <span>{wishlist.creator.name}</span>
                          </a>
                        </TableCell>
                        <TableCell>
                          <div className="flex flex-wrap gap-3 lg:justify-end">
                            <Popover>
                              <PopoverTrigger aria-label="Actions">
                                <DotsHorizontalRounded className="size-5" />
                              </PopoverTrigger>
                              <PopoverContent className="border-0 p-0 shadow-none">
                                <Menu>
                                  <MenuItem variant="danger" onClick={() => void destroy(wishlist)}>
                                    <BookmarkX className="size-5" /> Unfollow
                                  </MenuItem>
                                </Menu>
                              </PopoverContent>
                            </Popover>
                          </div>
                        </TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              </div>
            ) : null}
          </div>
        ) : (
          <Placeholder>
            <PlaceholderImage src={placeholder} />
            <h2>Follow wishlists that inspire you</h2>
            Bookmark and organize your desired products with ease
            <a href="/help/article/343-wishlists" target="_blank" rel="noreferrer">
              Learn more about wishlists
            </a>
          </Placeholder>
        )}
      </section>
    </Layout>
  );
}
