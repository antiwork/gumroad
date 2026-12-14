# frozen_string_literal: true

describe TranscodeVideoForStreamingWorker do
  describe "#perform" do
    let(:product) { create(:product_with_video_file) }

    context "when the product file is not transcodable" do
      let(:product_file) { product.product_files.first }

      it "notifies the creator and does not create a transcoding job" do
        expect(product_file.transcodable?).to be(false)

        expect do
          described_class.new.perform(product_file.id)
        end
          .to change { TranscodedVideo.count }.by(0)
          .and have_enqueued_mail(ContactingCreatorMailer, :video_transcode_failed).with(product_file.id)
      end

      it "does nothing if `#attempt_to_transcode?` returns `false`" do
        create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key, state: "completed")
        expect(ContactingCreatorMailer).to_not receive(:video_transcode_failed)

        expect(product_file.transcodable?).to be(false)
        expect(product_file.attempt_to_transcode?).to be(false)

        expect do
          described_class.new.perform(product_file.id)
        end.to_not change { TranscodedVideo.count }
      end
    end

    context "when the product file is transcodable" do
      let(:product_file) do
        product_file = product.product_files.first
        product_file.update!(width: 854, height: 480)
        product_file
      end

      before do
        expect(product_file.transcodable?).to be(true)

        mediaconvert_client_double = double("mediaconvert_client")
        allow(mediaconvert_client_double).to receive(:job).and_return(OpenStruct.new({ id: "abc-123" }))
        allow_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job).and_return(mediaconvert_client_double)
      end

      it "does nothing when the product file is deleted" do
        product_file.delete!

        expect do
          described_class.new.perform(product_file.id)
        end.to_not change { TranscodedVideo.count }
      end

      it "creates a transcoded_video record and marks it as completed if there's already another duplicate completed one" do
        completed_transcode = create(:transcoded_video, original_video_key: product_file.s3_key, transcoded_video_key: product_file.s3_key + ".transcoded", state: "completed")
        expect_any_instance_of(Aws::MediaConvert::Client).not_to receive(:create_job)

        expect do
          described_class.new.perform(product_file.id)
        end.to change { TranscodedVideo.count }.by(1)

        transcoded_video = TranscodedVideo.last!
        expect(transcoded_video.original_video_key).to eq(completed_transcode.original_video_key)
        expect(transcoded_video.transcoded_video_key).to eq(completed_transcode.transcoded_video_key)
      end

      it "marks the product file as transcoded for HLS when it completes from an existing HLS rendition" do
        expect(product_file.is_transcoded_for_hls).to be(false)
        create(:transcoded_video, original_video_key: product_file.s3_key, is_hls: true, state: "completed")
        expect_any_instance_of(Aws::MediaConvert::Client).not_to receive(:create_job)

        described_class.new.perform(product_file.id)

        expect(product_file.reload.is_transcoded_for_hls).to be(true)
      end

      it "creates a transcoded_video but doesn't process it if there's already another duplicate processing one" do
        processing_transcode = create(:transcoded_video, original_video_key: product_file.s3_key, transcoded_video_key: product_file.s3_key + ".transcoded", state: "processing")
        expect_any_instance_of(Aws::MediaConvert::Client).not_to receive(:create_job)

        expect do
          described_class.new.perform(product_file.id)
        end.to change { TranscodedVideo.count }.by(1)

        transcoded_video = TranscodedVideo.last!
        expect(transcoded_video.original_video_key).to eq(processing_transcode.original_video_key)
        expect(transcoded_video.streamable).to eq(product_file)
      end

      it "submits a job when the only duplicate processing row never got a job_id and is older than the grace period" do
        create(:transcoded_video, original_video_key: product_file.s3_key, transcoded_video_key: product_file.s3_key + ".transcoded",
                                  state: "processing", job_id: nil, created_at: TranscodedVideo::UNSUBMITTED_GRACE_PERIOD.ago - 1.minute)

        described_class.new.perform(product_file.id, ProductFile.name, described_class::MEDIACONVERT)

        expect(TranscodedVideo.last.job_id).to eq("abc-123")
      end

      it "transcodes the video and does not send the transcoding error email", :vcr do
        expect(ContactingCreatorMailer).to_not receive(:video_transcode_failed)

        expect do
          described_class.new.perform(product_file.id)
        end.to change { TranscodedVideo.count }.by(1)
      end

      it "does nothing if `#attempt_to_transcode?` returns `false`" do
        create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key, state: "completed")
        expect(ContactingCreatorMailer).to_not receive(:video_transcode_failed)

        expect(product_file.attempt_to_transcode?).to be(false)

        expect do
          described_class.new.perform(product_file.id)
        end.to_not change { TranscodedVideo.count }
      end

      it "marks the existing transcoded video still processing as failed, when `allowed_when_processing` is true" do
        transcoded_video = create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key, state: "processing")

        expect_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job)

        expect do
          described_class.new.perform(product_file.id, ProductFile.name, "mediaconvert", true)
        end.to change { TranscodedVideo.count }

        expect(transcoded_video.reload.state).to eq("error")
      end

      it "does not mark the existing transcoded video still processing as failed, when `allowed_when_processing` is false" do
        transcoded_video = create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key, state: "processing")

        expect do
          described_class.new.perform(product_file.id)
        end.to_not change { TranscodedVideo.count }

        expect(transcoded_video.reload.state).to eq("processing")
      end

      it "transcodes the video when input video key is more than 255 bytes long", :vcr do
        product_file.update!(url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/Identify+Relevant+important+FB+Groups+(Not+just+your+FB+Page)+of+your+geographical+location+area+and+post+OFFERS%2C+social+media+posts+there+also+to+get+Branding+%26+Visibility+%2B+more+likes+on+FB+Page+and+to+get+some+more+traction+from+your+audience+without+much+of+a+hassle.mov")

        expect do
          expect do
            described_class.new.perform(product_file.id)
          end.to_not raise_error
        end.to change { TranscodedVideo.count }.by(1)

        expect(TranscodedVideo.last.original_video_key).to eq(product_file.s3_key)
        expect(TranscodedVideo.last.transcoded_video_key).to eq("specs/Identify+Relevant+important+FB+Groups+(Not+just+your+FB+Page)+of+your+geographical+location+area+and+post+OFFERS%2C+social+media+posts+there+also+to+get+Branding+%26+Visibility+%2B+more+likes+on+FB+Page+and+to+get+some+more+traction+from+your+audience+without+much+of+a+hassle/hls/")
      end

      describe "transcode using MediaConvert" do
        before do
          product_file.update!(height: 1080)

          @mediaconvert_job_params = {
            queue: MEDIACONVERT_QUEUE,
            role: MEDIACONVERT_ROLE,
            settings: {
              output_groups: [
                {
                  name: "Apple HLS",
                  output_group_settings: {
                    type: "HLS_GROUP_SETTINGS",
                    hls_group_settings: {
                      segment_length: 10,
                      min_segment_length: 0,
                      destination: "s3://#{S3_BUCKET}/specs/ScreenRecording/hls/index",
                      destination_settings: {
                        s3_settings: {
                          access_control: {
                            canned_acl: "PUBLIC_READ"
                          }
                        }
                      }
                    }
                  },
                  outputs: [
                    {
                      preset: "hls_480p",
                      name_modifier: "_480p"
                    },
                    {
                      preset: "hls_1080p",
                      name_modifier: "_1080p"
                    }
                  ]
                }
              ],
              inputs: [
                {
                  audio_selectors: {
                    "Audio Selector 1": {
                      default_selection: "DEFAULT"
                    }
                  },
                  video_selector: {
                    rotate: "AUTO"
                  },
                  file_input: "s3://#{S3_BUCKET}/specs/ScreenRecording.mov"
                }
              ]
            },
            acceleration_settings: {
              mode: "DISABLED"
            }
          }
        end

        it "creates MediaConvert job and a TranscodedVideo object" do
          expect_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job).with(@mediaconvert_job_params)

          expect do
            described_class.new.perform(product_file.id)
          end.to change { TranscodedVideo.count }.by(1)

          expect(TranscodedVideo.last.job_id).to eq "abc-123"
          expect(TranscodedVideo.last.transcoded_video_key).to eq "specs/ScreenRecording/hls/"
        end

        context "when the transcoder rejects the submission" do
          before do
            allow_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job)
              .and_raise(Aws::MediaConvert::Errors::BadRequestException.new(nil, "Invalid input"))
          end

          it "marks the created record as error instead of leaving it processing without a job" do
            expect do
              described_class.new.perform(product_file.id)
            end.to raise_error(Aws::MediaConvert::Errors::BadRequestException).and change { TranscodedVideo.count }.by(1)

            expect(TranscodedVideo.last.state).to eq "error"
            expect(TranscodedVideo.last.job_id).to be_nil
            expect(product_file.reload.transcoding_in_progress?).to be(false)
          end

          it "leaves the next attempt free to submit the job again" do
            expect { described_class.new.perform(product_file.id) }.to raise_error(Aws::MediaConvert::Errors::BadRequestException)

            allow_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job)
              .and_return(OpenStruct.new({ job: OpenStruct.new({ id: "abc-123" }) }))

            expect do
              described_class.new.perform(product_file.id)
            end.to change { TranscodedVideo.count }.by(1)

            expect(TranscodedVideo.last.job_id).to eq "abc-123"
          end

          it "raises the transcoder's error even when the record cannot be marked as error" do
            allow_any_instance_of(TranscodedVideo).to receive(:mark_error).and_raise(ActiveRecord::ConnectionNotEstablished)

            expect do
              described_class.new.perform(product_file.id)
            end.to raise_error(Aws::MediaConvert::Errors::BadRequestException)
          end
        end

        context "with GRMC", :freeze_time do
          before do
            allow(GlobalConfig).to receive(:get).and_call_original
            allow(GlobalConfig).to receive(:get).with("GRMC_API_KEY").and_return("test_api_key")
          end

          context "when request to GRMC is successful" do
            before do
              stub_request(:post, described_class::GRMC_ENDPOINT)
                .to_return(status: 200, body: { job_id: "grmc-123" }.to_json, headers: { "Content-Type" => "application/json" })
            end

            it "creates a GRMC job, a TranscodedVideo object, and schedules a retry with AWS MediaConvert" do
              expect_any_instance_of(Aws::MediaConvert::Client).not_to receive(:create_job)

              expect do
                described_class.new.perform(product_file.id)
              end.to change { TranscodedVideo.count }.by(1)

              transcoded_video = TranscodedVideo.last!
              expect(transcoded_video.job_id).to eq "grmc-123"
              expect(transcoded_video.transcoded_video_key).to eq "specs/ScreenRecording/hls/"
              expect(transcoded_video.via_grmc).to be(true)
              expect(transcoded_video.streamable).to eq(product_file)

              expect(described_class).to have_enqueued_sidekiq_job(product_file.id, ProductFile.name, described_class::MEDIACONVERT,
                                                                   { "grmc_fallback_id" => transcoded_video.id }).in(24.hours)
            end

            it "leaves a newer job for the same source intact when the old fallback runs" do
              described_class.new.perform(product_file.id)
              product_file.delete!
              travel(23.hours)
              other = create(:streamable_video, url: product_file.url, width: 854, height: 480)
              stub_request(:post, described_class::GRMC_ENDPOINT).to_return(status: 200, body: { job_id: "new" }.to_json)
              described_class.new.perform(other.id)

              travel(1.hour)
              described_class.perform_one
              expect(other.transcoded_videos.processing.sole.job_id).to eq("new")
              HandleGrmcCallbackJob.new.perform("job_id" => "new", "status" => "success")
              expect(other.transcoded_videos.sole).to be_completed
            end

            it "defers a shared fallback until a newer submission gets its job ID" do
              described_class.new.perform(product_file.id)
              follower = create(:streamable_video, url: product_file.url, width: 854, height: 480)
              described_class.new.perform(follower.id)
              product_file.delete!
              travel(24.hours)
              other = create(:streamable_video, url: product_file.url, width: 854, height: 480)
              stub_request(:post, described_class::GRMC_ENDPOINT).to_return do
                described_class.perform_one
                { status: 200, body: { job_id: "new" }.to_json }
              end

              expect_any_instance_of(Aws::MediaConvert::Client).not_to receive(:create_job)
              described_class.new.perform(other.id)
              travel(1.minute)
              described_class.perform_one
              HandleGrmcCallbackJob.new.perform("job_id" => "new", "status" => "success")

              expect(TranscodedVideo.completed.pluck(:streamable_id)).to include(follower.id, other.id)
            end

            it "keeps the fallback retryable until MediaConvert exhausts its retries" do
              described_class.new.perform(product_file.id)
              fallback = described_class.jobs.sole
              travel(24.hours)
              error = Aws::MediaConvert::Errors::BadRequestException.new(nil, "Invalid input")
              allow_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job).and_raise(error)

              expect { described_class.perform_one }.to raise_error(error)
              expect(product_file.reload.transcoding_in_progress?).to be(true)
              expect { described_class.new.perform(*fallback.fetch("args")) }.to raise_error(error)
              described_class.sidekiq_retries_exhausted_block.call(fallback, error)

              expect(product_file.reload.transcoding_in_progress?).to be(false)
            end

            it "sends only the S3 URI of the source video" do
              described_class.new.perform(product_file.id)

              expect(WebMock).to(have_requested(:post, described_class::GRMC_ENDPOINT).with do |request|
                body = JSON.parse(request.body)
                body["s3_video_uri"] == "s3://#{S3_BUCKET}/specs/ScreenRecording.mov" && !body.key?("video_url")
              end)
            end

            context "when grmc_cloudfront_source is active" do
              before { Feature.activate(:grmc_cloudfront_source) }

              it "also sends a CloudFront URL for the source video, signed for 24 hours" do
                described_class.new.perform(product_file.id)

                expect(WebMock).to(have_requested(:post, described_class::GRMC_ENDPOINT).with do |request|
                  JSON.parse(request.body)["video_url"].start_with?(
                    "#{CLOUDFRONT_DOWNLOAD_DISTRIBUTION_URL}specs/ScreenRecording.mov?Expires=#{24.hours.from_now.to_i}&Signature="
                  )
                end)
              end

              it "escapes the source video key in the URL" do
                product_file.update!(url: "#{S3_BASE_URL}specs/Screen Recording (1).mov")

                described_class.new.perform(product_file.id)

                expect(WebMock).to(have_requested(:post, described_class::GRMC_ENDPOINT).with do |request|
                  JSON.parse(request.body)["video_url"].start_with?("#{CLOUDFRONT_DOWNLOAD_DISTRIBUTION_URL}specs/Screen%20Recording%20%281%29.mov?")
                end)
              end
            end
          end

          context "when GRMC rejects the request" do
            before do
              stub_request(:post, described_class::GRMC_ENDPOINT)
                .to_return(status: 500)
            end

            it "creates MediaConvert job and a TranscodedVideo object" do
              expect_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job).with(@mediaconvert_job_params)

              expect do
                described_class.new.perform(product_file.id)
              end.to change { TranscodedVideo.count }.by(1)

              transcoded_video = TranscodedVideo.last!
              expect(transcoded_video.job_id).to eq "abc-123"
              expect(transcoded_video.transcoded_video_key).to eq "specs/ScreenRecording/hls/"
              expect(transcoded_video.via_grmc).to be(false)
              expect(transcoded_video.streamable).to eq(product_file)
            end
          end

          context "when GRMC is busy" do
            before do
              stub_request(:post, described_class::GRMC_ENDPOINT)
                .to_return(status: 429)
              allow(described_class).to receive(:rand).and_return(0)
            end

            it "asks GRMC again later instead of creating a MediaConvert job" do
              expect_any_instance_of(Aws::MediaConvert::Client).not_to receive(:create_job)

              expect do
                described_class.new.perform(product_file.id)
              end.to change { TranscodedVideo.count }.by(1)

              expect(TranscodedVideo.last!).to be_waiting_for_grmc
              expect(product_file.reload.transcoding_in_progress?).to be(true)
              expect(product_file.transcoded_videos.load).to be_present
              expect(product_file.transcoding_in_progress?).to be(true)
              expect(described_class).to have_enqueued_sidekiq_job(product_file.id, ProductFile.name, { "grmc_retry_id" => TranscodedVideo.sole.id })
                .in(described_class::GRMC_RETRY_DELAY)
            end

            it "submits the video to GRMC once it has room" do
              described_class.new.perform(product_file.id)
              stub_request(:post, described_class::GRMC_ENDPOINT)
                .to_return(status: 200, body: { job_id: "grmc-123" }.to_json, headers: { "Content-Type" => "application/json" })

              travel(2.hours)
              described_class.perform_one

              transcoded_video = TranscodedVideo.sole
              expect(transcoded_video.created_at).to eq(Time.current)
              expect(transcoded_video.job_id).to eq("grmc-123")
              expect(transcoded_video.via_grmc).to be(true)
            end

            it "keeps the original deadline and caps the final retry at the remaining minute" do
              described_class.new.perform(product_file.id)
              waiting = TranscodedVideo.sole
              travel(described_class::GRMC_WAIT_LIMIT - 1.minute)
              described_class.perform_one

              expect(TranscodedVideo.sole).to eq(waiting)
              expect(described_class).to have_enqueued_sidekiq_job(product_file.id, ProductFile.name, { "grmc_retry_id" => TranscodedVideo.sole.id }).in(1.minute)

              travel(1.minute)
              expect_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job).with(@mediaconvert_job_params)
              described_class.perform_one

              expect(TranscodedVideo.sole.job_id).to eq("abc-123")
              expect(described_class.jobs).to be_empty
              expect(WebMock).to have_requested(:post, described_class::GRMC_ENDPOINT).twice
            end

            it "keeps one retry when buyers revisit an expired video" do
              create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key, state: "completed", deleted_at: Time.current)
              redirect = create(:url_redirect, link: product, purchase: nil)
              redirect.enqueue_job_to_regenerate_deleted_transcoded_videos
              described_class.perform_one

              2.times do
                travel(1.minute)
                redirect.enqueue_job_to_regenerate_deleted_transcoded_videos
              end
              described_class.new.perform(product_file.id)

              expect(described_class.jobs.size).to eq(1)
              expect(TranscodedVideo.alive.sole).to be_waiting_for_grmc
              expect(WebMock).to have_requested(:post, described_class::GRMC_ENDPOINT).once
            end

            it "uses a shared callback that arrives before the retry" do
              described_class.new.perform(product_file.id)
              other = create(:streamable_video, url: product_file.url, width: 854, height: 480)
              create(:transcoded_video, streamable: other, original_video_key: other.s3_key, state: "processing", job_id: "shared")
              HandleGrmcCallbackJob.new.perform("job_id" => "shared", "status" => "success")
              expect(product_file.transcoded_videos.sole).to be_completed

              travel(described_class::GRMC_RETRY_DELAY)
              described_class.perform_one
              expect(described_class.jobs).to be_empty
              expect(WebMock).to have_requested(:post, described_class::GRMC_ENDPOINT).once
            end

            it "keeps a shared playlist when the callback arrives during the GRMC request" do
              stub_request(:post, described_class::GRMC_ENDPOINT).to_return do
                other = create(:streamable_video, url: product_file.url, width: 854, height: 480)
                create(:transcoded_video, streamable: other, original_video_key: other.s3_key, state: "processing", job_id: "shared")
                HandleGrmcCallbackJob.new.perform("job_id" => "shared", "status" => "success")
                { status: 429 }
              end

              described_class.new.perform(product_file.id)

              expect(product_file.transcoded_videos.sole).to be_completed
              expect(product_file.reload.is_transcoded_for_hls).to be(true)
            end

            it "keeps the retry if the file with a failed GRMC job disappears before MediaConvert runs" do
              described_class.new.perform(product_file.id)
              other = create(:streamable_video, url: product_file.url, width: 854, height: 480)
              create(:transcoded_video, streamable: other, original_video_key: other.s3_key, state: "processing", job_id: "shared")
              HandleGrmcCallbackJob.new.perform("job_id" => "shared", "status" => "failure")
              other.delete!

              expect(product_file.transcoded_videos.sole).to be_waiting_for_grmc
              expect(described_class.jobs.size).to eq(2)
              stub_request(:post, described_class::GRMC_ENDPOINT).to_return(status: 200, body: { job_id: "recovered" }.to_json)
              travel(described_class::GRMC_RETRY_DELAY)
              2.times { described_class.perform_one }
              expect(product_file.transcoded_videos.sole.job_id).to eq("recovered")
            end

            it "retries a waiting file when MediaConvert fails for another file with the same source" do
              other = create(:streamable_video, url: product_file.url, width: 854, height: 480)
              video = create(:transcoded_video, streamable: other, original_video_key: other.s3_key, state: "processing", job_id: nil)
              described_class.new.perform(product_file.id)
              video.update!(job_id: "shared")
              detail = { "jobId" => "shared", "status" => "ERROR" }
              HandleSnsMediaconvertEventWorker.new.perform("Type" => "Notification", "Message" => { detail: }.to_json)
              expect(video.reload).to be_error

              stub_request(:post, described_class::GRMC_ENDPOINT).to_return(status: 200, body: { job_id: "recovered" }.to_json)
              travel(described_class::GRMC_RETRY_DELAY)
              described_class.perform_one

              expect(product_file.transcoded_videos.sole.job_id).to eq("recovered")
            end

            it "retries a copied video if the seller deletes the original during the wait" do
              described_class.new.perform(product_file.id)
              copy = ProductDuplicatorService.new(product.id).duplicate.product_files.sole
              product_file.delete!
              stub_request(:post, described_class::GRMC_ENDPOINT).to_return(status: 200, body: { job_id: "grmc-copy" }.to_json)

              travel(2 * described_class::GRMC_RETRY_DELAY)
              described_class.perform_one
              described_class.perform_one

              expect(copy.transcoded_videos.alive.sole.job_id).to eq("grmc-copy")
              HandleGrmcCallbackJob.new.perform("job_id" => "grmc-copy", "status" => "success")
              expect(copy.reload.is_transcoded_for_hls).to be(true)
            end

            it "settles a copy of a waiting video when MediaConvert finishes the source" do
              described_class.new.perform(product_file.id)
              copy = ProductDuplicatorService.new(product.id).duplicate.product_files.sole
              travel(described_class::GRMC_WAIT_LIMIT)
              described_class.perform_one

              detail = {
                "jobId" => "abc-123",
                "status" => "COMPLETE",
                "outputGroupDetails" => [{ "playlistFilePaths" => ["s3://#{S3_BUCKET}/specs/ScreenRecording/hls/index.m3u8"] }]
              }
              HandleSnsMediaconvertEventWorker.new.perform("Type" => "Notification", "Message" => { detail: }.to_json)

              expect(copy.transcoded_videos.sole).to be_completed
              expect(copy.reload.is_transcoded_for_hls).to be(true)
            end

            it "keeps the fallback for an overlapping submission that GRMC accepted" do
              described_class.new.perform(product_file.id)
              submitted = create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key,
                                                    state: "processing", via_grmc: true, job_id: "accepted")
              described_class.perform_in(24.hours, product_file.id, ProductFile.name, described_class::MEDIACONVERT, true)

              travel(described_class::GRMC_RETRY_DELAY)
              described_class.perform_one
              expect(product_file.transcoded_videos.sole).to eq(submitted)
              expect(submitted.reload).to be_processing

              travel(24.hours)
              described_class.perform_one
              expect(submitted.reload).to be_error
              expect(TranscodedVideo.processing.sole.job_id).to eq("abc-123")
            end

            it "keeps retrying when an overlapping submission still has no job ID" do
              described_class.new.perform(product_file.id)
              create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key,
                                        state: "processing", job_id: nil)
              travel(described_class::GRMC_RETRY_DELAY)
              described_class.perform_one

              expect(described_class.jobs.size).to eq(1)
              stub_request(:post, described_class::GRMC_ENDPOINT).to_return(status: 200, body: { job_id: "recovered" }.to_json)
              travel(described_class::GRMC_RETRY_DELAY)
              described_class.perform_one
              expect(TranscodedVideo.last!.job_id).to eq("recovered")
            end

            it "ignores the old MediaConvert fallback while a replacement video waits" do
              stub_request(:post, described_class::GRMC_ENDPOINT).to_return(status: 200, body: { job_id: "old" }.to_json)
              described_class.new.perform(product_file.id)
              travel(24.hours - 1.minute)
              product_file.update!(url: "#{S3_BASE_URL}specs/replacement.mov")
              stub_request(:post, described_class::GRMC_ENDPOINT).to_return(status: 429)
              described_class.new.perform(product_file.id)

              travel(1.minute)
              expect_any_instance_of(Aws::MediaConvert::Client).not_to receive(:create_job)
              described_class.perform_one

              expect(TranscodedVideo.last!).to be_waiting_for_grmc
              expect(described_class.jobs.size).to eq(1)
            end

            %w[GRMC MediaConvert].each do |provider|
              it "ignores a shared #{provider} callback after the waiting file changes source" do
                described_class.new.perform(product_file.id)
                other = create(:streamable_video, url: product_file.url, width: 854, height: 480)
                video = create(:transcoded_video, streamable: other, original_video_key: other.s3_key, state: "processing", job_id: "shared")
                product_file.update!(url: "#{S3_BASE_URL}specs/replacement.mov")

                if provider == "GRMC"
                  HandleGrmcCallbackJob.new.perform("job_id" => "shared", "status" => "success")
                else
                  detail = { "jobId" => "shared", "status" => "COMPLETE",
                             "outputGroupDetails" => [{ "playlistFilePaths" => ["s3://#{S3_BUCKET}/specs/ScreenRecording/hls/index.m3u8"] }] }
                  HandleSnsMediaconvertEventWorker.new.perform("Type" => "Notification", "Message" => { detail: }.to_json)
                end

                expect(video.reload).to be_completed
                expect(product_file.reload.is_transcoded_for_hls).to be(false)
                expect(product_file.transcoded_videos.sole).to be_error
              end
            end

            it "does not start a second retry for a replacement video" do
              described_class.new.perform(product_file.id)
              travel(1.minute)
              product_file.update!(url: "#{S3_BASE_URL}specs/replacement.mov")
              described_class.new.perform(product_file.id)

              travel(described_class::GRMC_RETRY_DELAY - 1.minute)
              described_class.perform_one

              expect(described_class.jobs.size).to eq(1)
              expect(TranscodedVideo.first).to be_error
              expect(TranscodedVideo.last).to be_waiting_for_grmc
              expect(WebMock).to have_requested(:post, described_class::GRMC_ENDPOINT).twice
            end

            it "stops reporting progress after the final MediaConvert attempt fails" do
              described_class.new.perform(product_file.id)
              retry_job = described_class.jobs.sole
              travel(described_class::GRMC_WAIT_LIMIT)
              error = Aws::MediaConvert::Errors::BadRequestException.new(nil, "Invalid input")
              allow_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job).and_raise(error)

              expect { described_class.perform_one }.to raise_error(error)
              expect(product_file.reload.transcoding_in_progress?).to be(true)
              described_class.sidekiq_retries_exhausted_block.call(retry_job, error)

              expect(product_file.reload.transcoding_in_progress?).to be(false)
              expect(product_file.transcoded_videos.pluck(:state)).to eq(%w[error error])
            end

            context "when another file joins the rejected submission" do
              let!(:other) { create(:streamable_video, url: product_file.url, width: 854, height: 480) }

              before do
                stub_request(:post, described_class::GRMC_ENDPOINT).to_return do
                  described_class.new.perform(other.id)
                  { status: 429 }
                end
                described_class.new.perform(product_file.id)
                stub_request(:post, described_class::GRMC_ENDPOINT).to_return(status: 200, body: { job_id: "grmc-123" }.to_json)
              end

              it "submits one MediaConvert job when both files reach the deadline together" do
                calls = 0
                allow_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job) do
                  calls += 1
                  described_class.perform_one if calls == 1
                  OpenStruct.new(job: OpenStruct.new(id: "shared-fallback"))
                end

                travel(described_class::GRMC_WAIT_LIMIT)
                described_class.perform_one
                expect(calls).to eq(1)
                expect(TranscodedVideo.where(state: "waiting_for_grmc").count).to eq(1)

                travel(1.minute)
                described_class.perform_one
                expect(calls).to eq(1)
                expect(described_class.jobs).to be_empty
                detail = { "jobId" => "shared-fallback", "status" => "COMPLETE",
                           "outputGroupDetails" => [{ "playlistFilePaths" => ["s3://#{S3_BUCKET}/specs/ScreenRecording/hls/index.m3u8"] }] }
                HandleSnsMediaconvertEventWorker.new.perform("Type" => "Notification", "Message" => { detail: }.to_json)
                expect(TranscodedVideo.completed.pluck(:streamable_id)).to match_array([product_file.id, other.id])
              end

              it "finishes both files with a single submission" do
                expect(described_class.jobs.size).to eq(2)
                travel(described_class::GRMC_RETRY_DELAY)
                2.times { described_class.perform_one }

                expect(described_class.jobs.sole.fetch("args")[2]).to eq(described_class::MEDIACONVERT)
                HandleGrmcCallbackJob.new.perform("job_id" => "grmc-123", "status" => "success")
                expect(TranscodedVideo.completed.pluck(:streamable_id)).to match_array([product_file.id, other.id])
                expect(TranscodedVideo.count).to eq(2)
              end

              %w[deletes replaces].each do |action|
                it "keeps one fallback if the seller #{action} the file that submitted the shared job" do
                  travel(described_class::GRMC_RETRY_DELAY)
                  2.times { described_class.perform_one }
                  owner = TranscodedVideo.via_grmc.sole.streamable
                  follower = owner == product_file ? other : product_file
                  if action == "deletes"
                    owner.delete!
                  else
                    owner.update!(url: "#{S3_BASE_URL}specs/replacement.mov")
                  end

                  expect(described_class.jobs.size).to eq(1)
                  travel(24.hours)
                  described_class.perform_one

                  expect(follower.transcoded_videos.processing.sole.job_id).to eq("abc-123")
                  expect(TranscodedVideo.where(job_id: "abc-123").sole.original_video_key).to eq(follower.s3_key)
                end
              end

              it "retries the second file when the seller deletes the first" do
                product_file.delete!
                travel(described_class::GRMC_RETRY_DELAY)
                described_class.jobs.size.times { described_class.perform_one }

                expect(other.transcoded_videos.alive.sole.job_id).to eq("grmc-123")
                HandleGrmcCallbackJob.new.perform("job_id" => "grmc-123", "status" => "success")
                expect(other.reload.is_transcoded_for_hls).to be(true)
              end
            end
          end

          context "when GRMC can't be reached" do
            before do
              allow(described_class).to receive(:rand).and_return(0)
              expect_any_instance_of(Aws::MediaConvert::Client).not_to receive(:create_job)
            end

            [502, 503, 504].each do |status|
              it "asks GRMC again later when kamal-proxy answers #{status}" do
                stub_request(:post, described_class::GRMC_ENDPOINT).to_return(status:)

                described_class.new.perform(product_file.id)

                expect(described_class).to have_enqueued_sidekiq_job(product_file.id, ProductFile.name, { "grmc_retry_id" => TranscodedVideo.sole.id })
                  .in(described_class::GRMC_RETRY_DELAY)
              end
            end

            [Errno::ECONNREFUSED, Errno::ECONNABORTED, Errno::EPIPE, EOFError, Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout].each do |error|
              it "asks GRMC again later after #{error}" do
                stub_request(:post, described_class::GRMC_ENDPOINT).to_raise(error)

                expect do
                  described_class.new.perform(product_file.id)
                end.to change { TranscodedVideo.count }.by(1)

                expect(TranscodedVideo.last!).to be_waiting_for_grmc
                expect(described_class).to have_enqueued_sidekiq_job(product_file.id, ProductFile.name, { "grmc_retry_id" => TranscodedVideo.sole.id })
                  .in(described_class::GRMC_RETRY_DELAY)
              end
            end
          end

          context "when a Sidekiq shutdown interrupts the job" do
            it "marks its transcoded video as failed while the GRMC request is in flight, so the requeued job can submit it again" do
              stub_request(:post, described_class::GRMC_ENDPOINT).to_raise(Sidekiq::Shutdown)

              expect do
                described_class.new.perform(product_file.id)
              end.to raise_error(Sidekiq::Shutdown)

              expect(TranscodedVideo.last!.state).to eq("error")

              stub_request(:post, described_class::GRMC_ENDPOINT)
                .to_return(status: 200, body: { job_id: "grmc-123" }.to_json, headers: { "Content-Type" => "application/json" })

              expect do
                described_class.new.perform(product_file.id)
              end.to change { TranscodedVideo.count }.by(1)

              expect(TranscodedVideo.last!.job_id).to eq("grmc-123")
            end

            it "keeps its transcoded video processing once GRMC has accepted the job" do
              stub_request(:post, described_class::GRMC_ENDPOINT)
                .to_return(status: 200, body: { job_id: "grmc-123" }.to_json, headers: { "Content-Type" => "application/json" })
              allow(described_class).to receive(:perform_in).and_raise(Sidekiq::Shutdown)

              expect do
                described_class.new.perform(product_file.id)
              end.to raise_error(Sidekiq::Shutdown)

              transcoded_video = TranscodedVideo.last!
              expect(transcoded_video.state).to eq("processing")
              expect(transcoded_video.job_id).to eq("grmc-123")
            end

            it "leaves its transcoded video completed when another job's callback settled it during the GRMC request" do
              stub_request(:post, described_class::GRMC_ENDPOINT).to_return do
                TranscodedVideo.last!.mark_completed
                raise Sidekiq::Shutdown
              end

              expect do
                described_class.new.perform(product_file.id)
              end.to raise_error(Sidekiq::Shutdown)

              expect(TranscodedVideo.last!.state).to eq("completed")
            end
          end
        end

        it "transcodes the video and does not send the transcoding error email", :vcr do
          expect(ContactingCreatorMailer).to_not receive(:video_transcode_failed)

          expect do
            described_class.new.perform(product_file.id)
          end.to change { TranscodedVideo.count }.by(1)
        end

        it "does nothing if `#attempt_to_transcode?` returns `false`" do
          create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key, state: "completed")
          expect(ContactingCreatorMailer).to_not receive(:video_transcode_failed)

          expect(product_file.attempt_to_transcode?).to be(false)

          expect do
            described_class.new.perform(product_file.id)
          end.to_not change { TranscodedVideo.count }
        end

        context "when transcoder param is set to MediaConvert" do
          it "transcodes the video using MediaConvert" do
            expect_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job)

            mediaconvert = described_class::MEDIACONVERT
            described_class.new.perform(product_file.id, ProductFile.name, mediaconvert)
          end
        end
      end
    end

    describe "output_key_prefix" do
      let(:product_file) { product.product_files.first }

      before do
        mediaconvert_client_double = double("mediaconvert_client")
        allow(mediaconvert_client_double).to receive(:job).and_return(OpenStruct.new({ id: "abc-123" }))
        allow_any_instance_of(Aws::MediaConvert::Client).to receive(:create_job).and_return(mediaconvert_client_double)
      end

      def transcoded_video_key_for(original_video_key)
        described_class.new.create_hls_transcode_job(product_file, original_video_key, 1080, described_class::MEDIACONVERT)
        TranscodedVideo.last!.transcoded_video_key
      end

      context "when repeated occurrences of extension is present in the filename" do
        it "generates the correct output_key_prefix" do
          original_video_key = "prefix/original/Ep 1.mp4 1-6 slides test.mp4 1-6 slides test.mp4 1-6 slides test.mp4"

          expect(transcoded_video_key_for(original_video_key)).to eq("prefix/original/Ep 1.mp4 1-6 slides test.mp4 1-6 slides test.mp4 1-6 slides test/hls/")
        end

        it "generates the correct output_key_prefix when filename contains multiple lines" do
          original_video_key = "prefix/original/Ep 1.mp4 1-6 slides test.mp4\n 1-6 slides test.mp4\n 1-6 slides test.mp4"

          expect(transcoded_video_key_for(original_video_key)).to eq("prefix/original/Ep 1.mp4 1-6 slides test.mp4\n 1-6 slides test.mp4\n 1-6 slides test/hls/")
        end
      end

      context "when repeated occurrences of extension is not present in the filename" do
        it "generates the correct output_key_prefix" do
          expect(transcoded_video_key_for("prefix/original/test.mp4")).to eq("prefix/original/test/hls/")
        end
      end

      context "when the extension contains regexp metacharacters" do
        it "strips the extension literally without compiling it as a pattern" do
          expect(transcoded_video_key_for("prefix/original/clip.m(p4")).to eq("prefix/original/clip/hls/")
        end
      end
    end
  end
end
