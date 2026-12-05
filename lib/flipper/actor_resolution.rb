# frozen_string_literal: true

module Flipper
  # Resolves the User a per-actor flag change was made for, so a hook can react to that account
  # alone. Handles the three shapes a caller can pass: the User itself, a wrapped
  # `Flipper::Types::Actor` (what `Feature.activate_user` builds), and a bare `flipper_id` string
  # (what the Flipper UI sends).
  module ActorResolution
    module_function

    def seller_for(thing)
      actor = thing.respond_to?(:actor) ? thing.actor : thing
      return actor if actor.is_a?(User)

      flipper_id = if actor.respond_to?(:flipper_id)
        actor.flipper_id
      elsif actor.respond_to?(:value)
        actor.value
      else
        actor
      end
      return unless flipper_id.to_s.start_with?("User;")

      User.find_by(id: flipper_id.to_s.split(";", 2).last)
    end
  end
end
