# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Check of the external tools of previews, not executed.

require_relative '../utils'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(Utils) do
        before do
          allow(described_class).to(receive_messages(silent_execute: nil, pdftoppm?: true, magick_policy_applied?: true))
          allow(described_class).to(receive(:execute).with(:magick, 'identify', '-list', 'font', mode: :capture).and_return(["Path: /type.xml\n  Font: Courier\n    family: Courier\n"]))
        end

        it 'accepts a font of ImageMagick' do
          expect { described_class.check_tools([], font: 'Courier') }.not_to(raise_error)
        end

        it 'refuses a missing font, before any preview is generated' do
          expect { described_class.check_tools([], font: 'Other') }.to(raise_error(EnvironmentError, /Missing font Other.*magick identify -list font.*thumb_text_font/))
        end

        it 'does not need the font if texts are skipped' do
          expect { described_class.check_tools([:plaintext], font: 'Other') }.not_to(raise_error)
        end
      end
    end
  end
end
