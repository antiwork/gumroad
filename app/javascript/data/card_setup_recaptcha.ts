import { cast } from "$app/utils/cast";

// The server's proof that the buyer passed the CAPTCHA while saving a card. Sent with the order in
// place of a second CAPTCHA token, and with the next card if this one is declined.
export type CheckoutRecaptchaPass = { token: string; cardAttemptsLeft: number };

// `challenge` asks for the key that can show an image challenge, after the score key refused the buyer.
export type RunCardSetupRecaptcha = (options: { challenge: boolean }) => Promise<string>;

type CardSetupResponse = {
  checkout_recaptcha_pass?: string;
  card_attempts_left?: number;
  recaptcha_required?: boolean;
  recaptcha_challenge_offer?: string | null;
};

export class CardSetupRecaptcha {
  pass: CheckoutRecaptchaPass | null = null;

  constructor(private readonly run: RunCardSetupRecaptcha) {}

  // Sends the card setup with a live pass or a fresh CAPTCHA token, and tries again when the server
  // says the pass expired or offers the image challenge.
  async submit(send: (params: Record<string, unknown>) => Promise<Response>): Promise<Response> {
    if (this.pass && this.pass.cardAttemptsLeft > 0) {
      const { response, data } = await this.receive(send({ checkout_recaptcha_pass: this.pass.token }));
      if (response.ok || !data.recaptcha_required) return response;
    }

    const first = await this.receive(send({ "g-recaptcha-response": await this.run({ challenge: false }) }));
    const offer = first.data.recaptcha_challenge_offer;
    if (first.response.ok || !offer) return first.response;

    const second = await this.receive(
      send({ "g-recaptcha-response": await this.run({ challenge: true }), recaptcha_challenge_offer: offer }),
    );
    return second.response;
  }

  private async receive(request: Promise<Response>) {
    const response = await request;
    const data = await this.readPass(response);
    return { response, data };
  }

  async readPass(response: Response) {
    // Cloned because the caller reads the body too.
    const data = cast<CardSetupResponse>(await response.clone().json());
    if (data.checkout_recaptcha_pass)
      this.pass = { token: data.checkout_recaptcha_pass, cardAttemptsLeft: data.card_attempts_left ?? 0 };
    else if (response.status < 500) this.pass = null;
    return data;
  }
}
