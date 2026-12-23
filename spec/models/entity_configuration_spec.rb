require 'rails_helper'

RSpec.describe EntityConfiguration, :type => :model do
  describe ".current" do
    context "when it doesn't have a existent configuration" do
      it "returns a new configuration" do
        expect(EntityConfiguration.current).to be_new_record
      end
    end

    context "when it has a persited configuration" do
      it "return the first persited configuration" do
        entity_configuration = EntityConfiguration.create
        expect(EntityConfiguration.current).to eq entity_configuration
      end
    end
  end

  describe '#ibge_code' do
    it 'accepts a 7-digit IBGE code' do
      config = EntityConfiguration.new(ibge_code: '2304400')
      config.valid?
      expect(config.ibge_code).to eq('2304400')
      expect(config.errors[:ibge_code]).to be_empty
    end

    it 'strips non-digits before validating' do
      config = EntityConfiguration.new(ibge_code: '2.304.400')
      config.valid?
      expect(config.ibge_code).to eq('2304400')
    end

    it 'rejects codes that are not 7 digits' do
      config = EntityConfiguration.new(ibge_code: '123')
      expect(config).not_to be_valid
      expect(config.errors[:ibge_code]).to be_present
    end
  end

  describe '#logo_io_for_report' do
    let(:png_data) do
      Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
    end

    def configuration_with_logo
      file = Tempfile.new(['logo', '.png'])
      file.binmode
      file.write(png_data)
      file.flush
      file.rewind

      config = create(:entity_configuration)
      config.logo = file
      config.save!
      config
    ensure
      file.close!
    end

    it 'lê o brasão mesmo quando o uploader volta sem o arquivo aberto' do
      config = configuration_with_logo
      config.logo.instance_variable_set(:@file, nil)

      io = config.logo_io_for_report

      expect(io).to be_present
      expect(io.read).to eq(png_data)
    end

    it 'lê o brasão depois de serializar a configuração como no cache' do
      config = configuration_with_logo
      restored = Marshal.load(Marshal.dump(config))

      io = restored.logo_io_for_report

      expect(io).to be_present
      expect(io.read).to eq(png_data)
    end
  end
end
