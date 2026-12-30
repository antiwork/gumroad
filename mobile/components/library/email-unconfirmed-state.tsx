import { useResendConfirmationEmail } from "@/components/library/use-resend-confirmation-email";
import { Button } from "@/components/ui/button";
import { Text } from "@/components/ui/text";
import { View } from "react-native";

const INTRO_MESSAGE = "We emailed you a confirmation link. Open it, then come back here.";
const SENT_MESSAGE = "We sent you a new email. Check your inbox and spam folder.";

const statusMessage = (state: ReturnType<typeof useResendConfirmationEmail>["state"]) => {
  if (state === "throttled") return "We just sent you an email. Please wait a minute before asking for another.";
  if (state === "failed") return "We couldn't send the email. Check your connection and try again.";
  return null;
};

export const EmailUnconfirmedState = ({
  isRefreshing,
  onRefresh,
}: {
  isRefreshing: boolean;
  onRefresh: () => void;
}) => {
  const { resend, state, secondsLeft, hasSent, isSending } = useResendConfirmationEmail(onRefresh);
  const message = statusMessage(state);
  const intro = hasSent ? SENT_MESSAGE : INTRO_MESSAGE;
  const resendDisabled = isSending || secondsLeft > 0;

  return (
    <View className="items-center gap-4 px-8 py-24">
      <Text className="text-center text-lg font-bold">Confirm your email to see your library</Text>
      <Text className="text-center" accessibilityLiveRegion="polite">
        {intro}
      </Text>
      {message ? (
        <Text className="text-center text-sm text-muted" accessibilityLiveRegion="polite">
          {message}
        </Text>
      ) : null}
      <View className="w-full gap-3">
        <Button variant="primary" disabled={isRefreshing} onPress={onRefresh}>
          <Text>I&apos;ve confirmed my email</Text>
        </Button>
        <Button disabled={resendDisabled} onPress={resend}>
          <Text>{secondsLeft > 0 ? `Send again in ${secondsLeft}s` : "Send the email again"}</Text>
        </Button>
      </View>
    </View>
  );
};
