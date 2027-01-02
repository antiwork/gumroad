type Place = string | { uri: string };

// In the browser a file stays at its address, and the browser saves it when a person opens it.
export class File {
  static downloadFileAsync = async (url: string) => new File(url);

  uri: string;

  constructor(...places: Place[]) {
    this.uri = places.map((place) => (typeof place === "string" ? place : place.uri)).join("/");
  }

  base64 = async () => {
    const response = await fetch(this.uri);
    const bytes = new Uint8Array(await response.arrayBuffer());
    return btoa(Array.from(bytes, (byte) => String.fromCharCode(byte)).join(""));
  };
}

export class Directory extends File {
  exists = true;
}

export const Paths = { cache: "" };
